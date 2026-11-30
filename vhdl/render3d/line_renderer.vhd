library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- line_renderer -- draws one screen line at a time, just ahead of the
-- display ("racing the beam", Q1).  C reference: raster.c (bit-exact).
--
-- Two line buffers, 640 words each: covered(1) & colour(20) & depth(27).
-- While the display reads line y from one buffer, line y+1 is drawn into
-- the other (buffer = line number mod 2). The display clears each pixel as
-- it reads it, so a buffer is empty again by the time it is drawn into.
-- After reset both buffers are cleared once (INIT).
--
-- Per line: check the 62 group boxes; inside a matching group, check each
-- triangle's line range; for a triangle on the line, read its 3 corners
-- from the vertex store (cell ID -> addresses) and scan its column range.
-- Per pixel the 3 edge values and the depth are accumulators (adds only).
-- A pixel is drawn if all 3 edges are >= 0 and it is uncovered or nearer.
--
-- A new line_start while still drawing abandons the old line (whatever was
-- drawn is shown) and sets the sticky `missed` flag (Q17).
--
-- FSM:  INIT (clear) -> IDLE --line_start--> GROUP_CHK -> TRI_RD -> TRI_WAIT
--       -> VERT_RD <-> VERT_WAIT (3 corners) -> SPAN -> PIX <-> PIX_WAIT
--       -> next triangle (TRI_RD) / next group (GROUP_CHK) / IDLE
--------------------------------------------------------------------------
entity line_renderer is
    port (
        clock      : in  std_logic;
        reset      : in  std_logic;
        enable     : in  std_logic;                        -- object shown
        line_start : in  std_logic;
        line_y     : in  unsigned(8 downto 0);
        busy       : out std_logic;
        missed     : out std_logic;                        -- sticky
        -- from frame_setup (1-clock read latency)
        groups     : in  group_array_t;
        t_addr     : out unsigned(TRI_AW - 1 downto 0);
        t_data     : in  std_logic_vector(TRI_DW - 1 downto 0);
        v_addr     : out unsigned(VERT_AW - 1 downto 0);
        v_data     : in  std_logic_vector(VERT_DW - 1 downto 0);
        -- display side (compositor); data 1 clock after disp_rd
        disp_sel   : in  std_logic;                        -- buffer being shown
        disp_rd    : in  std_logic;
        disp_x     : in  unsigned(9 downto 0);
        disp_cov   : out std_logic;
        disp_color : out std_logic_vector(19 downto 0)
    );
end entity line_renderer;

architecture rtl of line_renderer is
    constant LB_DW : natural := 1 + 20 + DEPTH_W;           -- 48

    type state_t is (INIT, IDLE, GROUP_CHK, TRI_RD, TRI_WAIT, VERT_RD, VERT_WAIT, SPAN,
                     PIX, PIX_WAIT);
    signal state : state_t;

    signal y        : unsigned(8 downto 0);
    signal rsel     : std_logic;                           -- buffer being drawn
    signal gi       : integer range 0 to NGROUPS;
    signal k, kend  : unsigned(TRI_AW downto 0);
    signal tri      : tri_t;
    signal vk       : integer range 0 to 2;
    type vert3_t is array (0 to 2) of vert_t;
    signal c        : vert3_t;
    signal x, xmax  : signed(COORD_W - 1 downto 0);
    type e3_t is array (0 to 2) of signed(31 downto 0);
    signal e, de    : e3_t;                                -- edge values, x steps
    signal z        : signed(31 downto 0);                 -- depth accumulator
    signal clr_x    : unsigned(9 downto 0);
    signal missed_r : std_logic;

    -- line buffers
    type lb_addr_t is array (0 to 1) of std_logic_vector(9 downto 0);
    type lb_data_t is array (0 to 1) of std_logic_vector(LB_DW - 1 downto 0);
    signal lb_rd_addr, lb_wr_addr : lb_addr_t;
    signal lb_we      : std_logic_vector(1 downto 0);
    signal lb_din, lb_dout : lb_data_t;
    signal r_we       : std_logic;                          -- renderer write
    signal r_wr_x     : unsigned(9 downto 0);
    signal r_wr_data  : std_logic_vector(LB_DW - 1 downto 0);
    signal d_clr      : std_logic;                          -- display clears 1 clock after reading
    signal d_clr_x    : unsigned(9 downto 0);
    signal d_clr_sel  : std_logic;                          -- buffer to clear

    -- Corner k of a triangle, from its cell ID (same as C tri_corners)
    function corner_addr(id : unsigned(ID_W - 1 downto 0); kin : integer) return unsigned is
        variable kk     : integer := kin;
        variable dj, di : integer;
    begin
        if id(0) = '1' and kk /= 0 then kk := 3 - kk; end if;          -- flip: swap 1 and 2
        if id(1) = '0' then
            case kk is when 0 => dj := 0; di := 0;  when 1 => dj := 0; di := 1;
                       when others => dj := 1; di := 0; end case;
        else
            case kk is when 0 => dj := 0; di := 1;  when 1 => dj := 1; di := 1;
                       when others => dj := 1; di := 0; end case;
        end if;
        return id(12) & (id(11 downto 7) + dj) & (id(6 downto 2) + di);
    end function;

    -- (b - a) x (p - a) style edge function, C raster.c edge()
    function edge(a, b : vert_t; px, py : signed) return signed is
    begin
        return resize((resize(b.sx, 16) - a.sx) * (resize(py, 16) - a.sy)
                    - (resize(b.sy, 16) - a.sy) * (resize(px, 16) - a.sx), 32);
    end function;

    -- this renderer owns buffer b while clearing, or while drawing into it
    function owns(b : integer; st : state_t; sel : std_logic) return boolean is
    begin
        return st = INIT or (st /= IDLE and ((sel = '1') = (b = 1)));
    end function;
begin

    t_addr <= k(TRI_AW - 1 downto 0);
    v_addr <= corner_addr(tri.id, vk);
    busy   <= '0' when state = IDLE or state = INIT else '1';
    missed <= missed_r;

    -- ---- line buffer ports ----
    gen_lb : for b in 0 to 1 generate
        lb_rd_addr(b) <= std_logic_vector(x(9 downto 0)) when owns(b, state, rsel)
                         else std_logic_vector(disp_x);
        -- The display only clears the buffer it is showing; the other one
        -- may already hold the next line.
        lb_we(b)      <= '1' when state = INIT
                         else r_we when owns(b, state, rsel)
                         else d_clr when (d_clr_sel = '1') = (b = 1)
                         else '0';
        lb_wr_addr(b) <= std_logic_vector(clr_x) when state = INIT
                         else std_logic_vector(r_wr_x) when owns(b, state, rsel)
                         else std_logic_vector(d_clr_x);
        lb_din(b)     <= r_wr_data when owns(b, state, rsel) and state /= INIT
                         else (others => '0');
        u_lb : entity work.bram
            generic map (SCREEN_W, 10, LB_DW)
            port map (clock, lb_rd_addr(b), lb_wr_addr(b), lb_we(b), lb_dout(b), lb_din(b));
    end generate;

    -- Display reads the buffer it is showing, then clears that pixel
    disp_cov   <= lb_dout(1)(LB_DW - 1)            when disp_sel = '1' else lb_dout(0)(LB_DW - 1);
    disp_color <= lb_dout(1)(LB_DW - 2 downto DEPTH_W) when disp_sel = '1'
                  else lb_dout(0)(LB_DW - 2 downto DEPTH_W);

    process (clock)
    begin
        if rising_edge(clock) then
            d_clr     <= disp_rd;
            d_clr_x   <= disp_x;
            d_clr_sel <= disp_sel;
        end if;
    end process;

    -- ---- renderer ----
    process (clock)
        variable lo, hi     : signed(COORD_W - 1 downto 0);
        variable word       : std_logic_vector(LB_DW - 1 downto 0);
        variable sy         : signed(COORD_W - 1 downto 0);
        variable zi         : signed(63 downto 0);
        variable tt         : tri_t;
    begin
        if rising_edge(clock) then
            r_we <= '0';
            if reset = '1' then
                state    <= INIT;
                clr_x    <= (others => '0');
                missed_r <= '0';
            elsif state /= INIT and state /= IDLE and line_start = '1' then
                -- Out of time: abandon this line, start the next (Q17)
                missed_r <= '1';
                y <= line_y;  rsel <= line_y(0);  gi <= 0;
                if enable = '1' then state <= GROUP_CHK; else state <= IDLE; end if;
            else
                case state is
                    when INIT =>                                -- clear both buffers
                        if clr_x = SCREEN_W - 1 then state <= IDLE; else clr_x <= clr_x + 1; end if;

                    when IDLE =>
                        if line_start = '1' and enable = '1' then
                            y <= line_y;  rsel <= line_y(0);  gi <= 0;
                            state <= GROUP_CHK;
                        end if;

                    when GROUP_CHK =>
                        if gi = NGROUPS then
                            state <= IDLE;
                        elsif groups(gi).count /= 0 and signed("00" & y) >= groups(gi).ymin
                              and signed("00" & y) <= groups(gi).ymax then
                            k     <= resize(groups(gi).first, TRI_AW + 1);
                            kend  <= resize(groups(gi).first, TRI_AW + 1) + groups(gi).count;
                            gi    <= gi + 1;
                            state <= TRI_RD;
                        else
                            gi <= gi + 1;
                        end if;

                    when TRI_RD =>
                        if k = kend then state <= GROUP_CHK; else state <= TRI_WAIT; end if;

                    when TRI_WAIT =>
                        tt  := unpack_tri(t_data);
                        tri <= tt;
                        if y >= tt.ymin and y <= tt.ymax then
                            vk    <= 0;
                            state <= VERT_RD;
                        else
                            k     <= k + 1;
                            state <= TRI_RD;
                        end if;

                    when VERT_RD =>
                        state <= VERT_WAIT;

                    when VERT_WAIT =>
                        c(vk) <= unpack_vert(v_data);
                        if vk = 2 then state <= SPAN; else vk <= vk + 1; state <= VERT_RD; end if;

                    -- Column range from the corners; edge and depth values at
                    -- the first column, and how much they change per column
                    when SPAN =>
                        sy := signed("000" & y);
                        lo := c(0).sx;  hi := c(0).sx;
                        for m in 1 to 2 loop
                            if c(m).sx < lo then lo := c(m).sx; end if;
                            if c(m).sx > hi then hi := c(m).sx; end if;
                        end loop;
                        if lo < 0 then lo := (others => '0'); end if;
                        if hi > SCREEN_W - 1 then hi := to_signed(SCREEN_W - 1, COORD_W); end if;
                        x    <= lo;
                        xmax <= hi;
                        e(0) <= edge(c(0), c(1), lo, sy);
                        e(1) <= edge(c(1), c(2), lo, sy);
                        e(2) <= edge(c(2), c(0), lo, sy);
                        de(0) <= resize(c(0).sy - c(1).sy, 32);            -- -(by - ay)
                        de(1) <= resize(c(1).sy - c(2).sy, 32);
                        de(2) <= resize(c(2).sy - c(0).sy, 32);
                        zi := resize(c(0).z, 64) + tri.dzdx * (resize(lo, 32) - c(0).sx)
                                                 + tri.dzdy * (resize(sy, 32) - c(0).sy);
                        z <= zi(31 downto 0);
                        state <= PIX;

                    when PIX =>
                        if x > xmax then
                            k     <= k + 1;
                            state <= TRI_RD;
                        elsif e(0) >= 0 and e(1) >= 0 and e(2) >= 0 then
                            state <= PIX_WAIT;                       -- read this pixel
                        else
                            x <= x + 1;  z <= z + tri.dzdx;
                            for m in 0 to 2 loop e(m) <= e(m) + de(m); end loop;
                        end if;

                    when PIX_WAIT =>
                        if rsel = '1' then word := lb_dout(1); else word := lb_dout(0); end if;
                        if word(LB_DW - 1) = '0' or z(DEPTH_W - 1 downto 0) < signed(word(DEPTH_W - 1 downto 0)) then
                            r_we      <= '1';
                            r_wr_x    <= unsigned(x(9 downto 0));
                            r_wr_data <= '1' & tri.color & std_logic_vector(z(DEPTH_W - 1 downto 0));
                        end if;
                        x <= x + 1;  z <= z + tri.dzdx;
                        for m in 0 to 2 loop e(m) <= e(m) + de(m); end loop;
                        state <= PIX;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
