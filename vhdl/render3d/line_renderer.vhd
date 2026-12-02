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
-- After reset both buffers are cleared once (S_INIT).
--
-- Per line: check the 62 group boxes; inside a matching group, check each
-- triangle's line range; for a triangle on the line, read its 3 corners
-- from the vertex store (cell ID -> addresses) and scan its column range.
-- Per pixel the 3 edge values and the depth are accumulators (adds only).
-- A pixel is drawn if all 3 edges are >= 0 and it is uncovered or nearer.
--
-- Speed (per-line deadline 3,200 clocks; measured on the blob, worst line
-- went 3,856 -> ~2,400 clocks with these):
--   * triangle checks take 1 clock each: S_TRI_CHK looks at triangle k-1's
--     data while triangle k is being read;
--   * pixels take 1 clock each: S_PIX reads pixel x from the line buffer while
--     the pixel before it (p_*) gets its depth test and write;
--   * a triangle's scan stops when it leaves the triangle (`was_in`): the
--     covered pixels of a triangle on one line are one unbroken run.
-- Same pixels as raster.c, just fewer clocks.
--
-- A new line_start while still drawing abandons the old line (whatever was
-- drawn is shown) and sets the sticky `missed` flag (Q17).
--
-- FSM (two-process: fsm_process computes every next value *_c,
-- clocked_process registers them):
--       S_INIT (clear) -> S_IDLE --line_start--> S_GROUP_CHK -> S_TRI_RD
--       -> S_TRI_CHK (1 clock per triangle not on this line) -> S_VERT_RD
--       <-> S_VERT_WAIT (3 corners) -> S_SPAN -> S_PIX (1 clock per pixel)
--       -> S_TRI_RD (next triangle) / S_GROUP_CHK (group done) / S_IDLE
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

    type state_t is (S_INIT, S_IDLE, S_GROUP_CHK, S_TRI_RD, S_TRI_CHK, S_VERT_RD,
                     S_VERT_WAIT, S_SPAN, S_PIX);
    signal state, state_c : state_t;

    signal y, y_c             : unsigned(8 downto 0);
    signal rsel, rsel_c       : std_logic;                       -- buffer being drawn
    signal gi, gi_c           : integer range 0 to NGROUPS;
    signal k, k_c, kend, kend_c : unsigned(TRI_AW downto 0);
    signal tri, tri_c         : tri_t;
    signal vk, vk_c           : integer range 0 to 2;
    type vert3_t is array (0 to 2) of vert_t;
    signal c, c_c             : vert3_t;
    signal x, x_c, xmax, xmax_c : signed(COORD_W - 1 downto 0);
    type e3_t is array (0 to 2) of signed(31 downto 0);
    signal e, e_c, de, de_c   : e3_t;                            -- edge values, x steps
    signal z, z_c             : signed(31 downto 0);             -- depth accumulator
    signal was_in, was_in_c   : std_logic;                       -- scan has been inside
    -- pixel waiting for its line-buffer data (second pipeline stage)
    signal p_valid, p_valid_c : std_logic;
    signal p_x, p_x_c         : unsigned(9 downto 0);
    signal p_z, p_z_c         : signed(DEPTH_W - 1 downto 0);
    signal clr_x, clr_x_c     : unsigned(9 downto 0);
    signal missed_r, missed_c : std_logic;

    -- line buffers
    type lb_addr_t is array (0 to 1) of std_logic_vector(9 downto 0);
    type lb_data_t is array (0 to 1) of std_logic_vector(LB_DW - 1 downto 0);
    signal lb_rd_addr, lb_wr_addr : lb_addr_t;
    signal lb_we      : std_logic_vector(1 downto 0);
    signal lb_din, lb_dout : lb_data_t;
    signal r_we, r_we_c           : std_logic;                -- renderer write
    signal r_wr_x, r_wr_x_c       : unsigned(9 downto 0);
    signal r_wr_data, r_wr_data_c : std_logic_vector(LB_DW - 1 downto 0);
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
        return st = S_INIT or (st /= S_IDLE and ((sel = '1') = (b = 1)));
    end function;
begin

    t_addr <= k(TRI_AW - 1 downto 0);
    v_addr <= corner_addr(tri.id, vk);
    busy   <= '0' when state = S_IDLE or state = S_INIT else '1';
    missed <= missed_r;

    -- ---- line buffer ports ----
    gen_lb : for b in 0 to 1 generate
        lb_rd_addr(b) <= std_logic_vector(x(9 downto 0)) when owns(b, state, rsel)
                         else std_logic_vector(disp_x);
        -- The display only clears the buffer it is showing; the other one
        -- may already hold the next line.
        lb_we(b)      <= '1' when state = S_INIT
                         else r_we when owns(b, state, rsel)
                         else d_clr when (d_clr_sel = '1') = (b = 1)
                         else '0';
        lb_wr_addr(b) <= std_logic_vector(clr_x) when state = S_INIT
                         else std_logic_vector(r_wr_x) when owns(b, state, rsel)
                         else std_logic_vector(d_clr_x);
        lb_din(b)     <= r_wr_data when owns(b, state, rsel) and state /= S_INIT
                         else (others => '0');
        u_lb : entity work.bram
            generic map (SCREEN_W, 10, LB_DW)
            port map (clock, lb_rd_addr(b), lb_wr_addr(b), lb_we(b), lb_dout(b), lb_din(b));
    end generate;

    -- Display reads the buffer it is showing, then clears that pixel.
    -- The output mux uses d_clr_sel (disp_sel as it was on the read clock),
    -- not disp_sel: the read of x = 639 also moves the compositor to the
    -- next line, which flips disp_sel before the data comes back.
    disp_cov   <= lb_dout(1)(LB_DW - 1)            when d_clr_sel = '1' else lb_dout(0)(LB_DW - 1);
    disp_color <= lb_dout(1)(LB_DW - 2 downto DEPTH_W) when d_clr_sel = '1'
                  else lb_dout(0)(LB_DW - 2 downto DEPTH_W);

    clocked_process : process (clock, reset)
    begin
        if (reset = '1') then
            state     <= S_INIT;
            y         <= (others => '0');
            rsel      <= '0';
            gi        <= 0;
            k         <= (others => '0');  kend <= (others => '0');
            tri       <= unpack_tri((others => '0'));
            vk        <= 0;
            c         <= (others => VERT_NONE);
            x         <= (others => '0');  xmax <= (others => '0');
            e         <= (others => (others => '0'));
            de        <= (others => (others => '0'));
            z         <= (others => '0');
            was_in    <= '0';
            p_valid   <= '0';
            p_x       <= (others => '0');
            p_z       <= (others => '0');
            clr_x     <= (others => '0');
            missed_r  <= '0';
            r_we      <= '0';
            r_wr_x    <= (others => '0');
            r_wr_data <= (others => '0');
            d_clr     <= '0';
            d_clr_x   <= (others => '0');
            d_clr_sel <= '0';
        elsif (rising_edge(clock)) then
            state     <= state_c;
            y         <= y_c;
            rsel      <= rsel_c;
            gi        <= gi_c;
            k         <= k_c;  kend <= kend_c;
            tri       <= tri_c;
            vk        <= vk_c;
            c         <= c_c;
            x         <= x_c;  xmax <= xmax_c;
            e         <= e_c;
            de        <= de_c;
            z         <= z_c;
            was_in    <= was_in_c;
            p_valid   <= p_valid_c;
            p_x       <= p_x_c;
            p_z       <= p_z_c;
            clr_x     <= clr_x_c;
            missed_r  <= missed_c;
            r_we      <= r_we_c;
            r_wr_x    <= r_wr_x_c;
            r_wr_data <= r_wr_data_c;
            -- display side: clear the pixel it read, 1 clock later
            d_clr     <= disp_rd;
            d_clr_x   <= disp_x;
            d_clr_sel <= disp_sel;
        end if;
    end process clocked_process;

    fsm_process : process (enable, line_start, line_y, groups, t_data, v_data,
                           state, y, rsel, gi, k, kend, tri, vk, c, x, xmax,
                           e, de, z, was_in, p_valid, p_x, p_z, clr_x,
                           missed_r, lb_dout, r_wr_x, r_wr_data)
        variable lo, hi     : signed(COORD_W - 1 downto 0);
        variable word       : std_logic_vector(LB_DW - 1 downto 0);
        variable sy         : signed(COORD_W - 1 downto 0);
        variable zi         : signed(63 downto 0);
        variable tt         : tri_t;
        variable inside     : boolean;
    begin
        -- defaults: hold every register, no pulses
        state_c     <= state;
        y_c         <= y;
        rsel_c      <= rsel;
        gi_c        <= gi;
        k_c         <= k;  kend_c <= kend;
        tri_c       <= tri;
        vk_c        <= vk;
        c_c         <= c;
        x_c         <= x;  xmax_c <= xmax;
        e_c         <= e;
        de_c        <= de;
        z_c         <= z;
        was_in_c    <= was_in;
        p_valid_c   <= '0';
        p_x_c       <= p_x;
        p_z_c       <= p_z;
        clr_x_c     <= clr_x;
        missed_c    <= missed_r;
        r_we_c      <= '0';
        r_wr_x_c    <= r_wr_x;
        r_wr_data_c <= r_wr_data;

        if (state /= S_INIT and state /= S_IDLE and line_start = '1') then
            -- Out of time: abandon this line, start the next (Q17)
            missed_c <= '1';
            y_c      <= line_y;
            rsel_c   <= line_y(0);
            gi_c     <= 0;
            if (enable = '1') then state_c <= S_GROUP_CHK; else state_c <= S_IDLE; end if;
        else
            -- Second pixel stage: the line-buffer word for p_x is here.
            -- Draw if the pixel is uncovered or this triangle is nearer.
            if (p_valid = '1') then
                if (rsel = '1') then word := lb_dout(1); else word := lb_dout(0); end if;
                if (word(LB_DW - 1) = '0' or p_z < signed(word(DEPTH_W - 1 downto 0))) then
                    r_we_c      <= '1';
                    r_wr_x_c    <= p_x;
                    r_wr_data_c <= '1' & tri.color & std_logic_vector(p_z);
                end if;
            end if;

            case state is
                when S_INIT =>                                  -- clear both buffers
                    if (clr_x = SCREEN_W - 1) then state_c <= S_IDLE; else clr_x_c <= clr_x + 1; end if;

                when S_IDLE =>
                    if (line_start = '1' and enable = '1') then
                        y_c     <= line_y;
                        rsel_c  <= line_y(0);
                        gi_c    <= 0;
                        state_c <= S_GROUP_CHK;
                    end if;

                when S_GROUP_CHK =>
                    if (gi = NGROUPS) then
                        state_c <= S_IDLE;
                    elsif (groups(gi).count /= 0 and signed("00" & y) >= groups(gi).ymin
                           and signed("00" & y) <= groups(gi).ymax) then
                        k_c     <= resize(groups(gi).first, TRI_AW + 1);
                        kend_c  <= resize(groups(gi).first, TRI_AW + 1) + groups(gi).count;
                        gi_c    <= gi + 1;
                        state_c <= S_TRI_RD;
                    else
                        gi_c <= gi + 1;
                    end if;

                -- Triangle k's address goes out now; from here on k runs one
                -- ahead of the triangle being checked.
                when S_TRI_RD =>
                    if (k = kend) then
                        state_c <= S_GROUP_CHK;
                    else
                        k_c     <= k + 1;
                        state_c <= S_TRI_CHK;
                    end if;

                -- t_data is triangle k-1; triangle k is being read.
                when S_TRI_CHK =>
                    tt    := unpack_tri(t_data);
                    tri_c <= tt;
                    if (y >= tt.ymin and y <= tt.ymax) then
                        vk_c    <= 0;
                        state_c <= S_VERT_RD;                   -- draw it, then S_TRI_RD reads k
                    elsif (k = kend) then
                        state_c <= S_GROUP_CHK;
                    else
                        k_c <= k + 1;                           -- check the next one next clock
                    end if;

                when S_VERT_RD =>
                    state_c <= S_VERT_WAIT;

                when S_VERT_WAIT =>
                    c_c(vk) <= unpack_vert(v_data);
                    if (vk = 2) then state_c <= S_SPAN; else vk_c <= vk + 1; state_c <= S_VERT_RD; end if;

                -- Column range from the corners; edge and depth values at the
                -- first column, and how much they change per column
                when S_SPAN =>
                    sy := signed("000" & y);
                    lo := c(0).sx;  hi := c(0).sx;
                    for m in 1 to 2 loop
                        if (c(m).sx < lo) then lo := c(m).sx; end if;
                        if (c(m).sx > hi) then hi := c(m).sx; end if;
                    end loop;
                    if (lo < 0) then lo := (others => '0'); end if;
                    if (hi > SCREEN_W - 1) then hi := to_signed(SCREEN_W - 1, COORD_W); end if;
                    x_c     <= lo;
                    xmax_c  <= hi;
                    e_c(0)  <= edge(c(0), c(1), lo, sy);
                    e_c(1)  <= edge(c(1), c(2), lo, sy);
                    e_c(2)  <= edge(c(2), c(0), lo, sy);
                    de_c(0) <= resize(c(0).sy - c(1).sy, 32);           -- -(by - ay)
                    de_c(1) <= resize(c(1).sy - c(2).sy, 32);
                    de_c(2) <= resize(c(2).sy - c(0).sy, 32);
                    zi := resize(c(0).z, 64) + tri.dzdx * (resize(lo, 32) - c(0).sx)
                                             + tri.dzdy * (resize(sy, 32) - c(0).sy);
                    z_c      <= zi(31 downto 0);
                    was_in_c <= '0';
                    state_c  <= S_PIX;

                -- One pixel per clock. Pixel x's line-buffer word is read now
                -- (lb_rd_addr = x); its test and write happen next clock in
                -- the second stage above.
                when S_PIX =>
                    inside := e(0) >= 0 and e(1) >= 0 and e(2) >= 0;
                    if (x > xmax or (was_in = '1' and not inside)) then
                        state_c <= S_TRI_RD;                    -- triangle done
                    else
                        if inside then
                            was_in_c  <= '1';
                            p_valid_c <= '1';
                            p_x_c     <= unsigned(x(9 downto 0));
                            p_z_c     <= z(DEPTH_W - 1 downto 0);
                        end if;
                        x_c <= x + 1;
                        z_c <= z + tri.dzdx;
                        for m in 0 to 2 loop e_c(m) <= e(m) + de(m); end loop;
                    end if;

                when OTHERS =>
                    state_c <= S_IDLE;
            end case;
        end if;
    end process fsm_process;

end architecture rtl;
