library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;
use work.fixed_pkg.all;

--------------------------------------------------------------------------
-- tri_setup -- build the slim triangle entries and group boxes for this
-- frame.  C reference: tri_setup.c (bit-exact, including the order the
-- triangles are written in).
--
-- Front end, per cell (layer, j, i), then per half:
--   read the 4 corner inside bits; if all inside, for each half read the 3
--   corner vertices and the normal, then: skip if a corner is invalid,
--   area = 0, or off screen; make it counter-clockwise (flip); clip the
--   line range; slope numerators; shade from the rotated normal; issue
--   dzdx and dzdy divides on consecutive clocks.
-- Collector: holds dzdx, then on dzdy writes the entry and grows its group
--   box. Results come back in issue order, so entries are written in the
--   same order as C.
-- The tag carries the rest of the entry: [0] which, [9:1] ymin,
--   [18:10] ymax, [31:19] id, [51:32] colour.
--
-- Front-end FSM:
--   CELL_ADDR <-> CELL_WAIT (4 corners) -> not all inside: NEXT_CELL
--   -> per half: VERT_RD <-> VERT_WAIT (3 corners + normal) -> CALC_AREA -> ORIENT
--   -> CLIP -> SHADE1 -> SHADE2 -> ISSUE_X -> ISSUE_Y -> NEXT_HALF
--------------------------------------------------------------------------
entity tri_setup is
    port (
        clock       : in  std_logic;
        reset       : in  std_logic;
        start       : in  std_logic;
        ca, sa      : in  fix_t;
        cb, sb      : in  fix_t;
        -- grid RAM read port (inside bits)
        g_addr      : out unsigned(GRID_AW - 1 downto 0);
        g_data      : in  std_logic_vector(GRID_DW - 1 downto 0);
        -- vertex store read port
        v_addr      : out unsigned(VERT_AW - 1 downto 0);
        v_data      : in  std_logic_vector(VERT_DW - 1 downto 0);
        -- normal RAM read port
        n_addr      : out unsigned(NORM_AW - 1 downto 0);
        n_data      : in  std_logic_vector(NORM_DW - 1 downto 0);
        -- shared divider
        div_valid   : out std_logic;
        div_numer   : out signed(DIV_NUMER_W - 1 downto 0);
        div_denom   : out signed(DIV_DENOM_W - 1 downto 0);
        div_tag     : out std_logic_vector(DIV_TAG_W - 1 downto 0);
        div_done    : in  std_logic;
        div_q       : in  signed(DIV_NUMER_W - 1 downto 0);
        div_tag_out : in  std_logic_vector(DIV_TAG_W - 1 downto 0);
        -- triangle RAM write port + group boxes
        t_we        : out std_logic;
        t_addr      : out unsigned(TRI_AW - 1 downto 0);
        t_data      : out std_logic_vector(TRI_DW - 1 downto 0);
        groups      : out group_array_t;
        tri_count   : out unsigned(TRI_AW - 1 downto 0);
        done        : out std_logic
    );
end entity tri_setup;

architecture rtl of tri_setup is
    type state_t is (IDLE, CELL_ADDR, CELL_WAIT, VERT_RD, VERT_WAIT, CALC_AREA, ORIENT,
                     CLIP, SHADE1, SHADE2, ISSUE_X, ISSUE_Y, NEXT_HALF, NEXT_CELL,
                     WAIT_DONE);
    signal state : state_t;

    signal layer      : std_logic;
    signal j, i       : unsigned(4 downto 0);
    signal half       : std_logic;
    signal ck         : integer range 0 to 3;               -- corner / read index
    signal all_in     : std_logic;

    type vert3_t is array (0 to 2) of vert_t;
    signal c          : vert3_t;                            -- corners a, b, c
    signal nx, ny, nz : fix_t;                              -- normal (Q2.10 in a fix_t)
    signal area       : signed(31 downto 0);
    signal flip       : std_logic;
    signal ymin, ymax : unsigned(8 downto 0);
    signal numx, numy : signed(DIV_NUMER_W - 1 downto 0);
    signal rx1, rz1   : fix_t;
    signal color      : std_logic_vector(19 downto 0);

    signal issued     : integer range 0 to MAX_TRIS;
    signal written    : integer range 0 to MAX_TRIS;
    signal front_done : std_logic;
    signal dzdx_hold  : signed(SLOPE_W - 1 downto 0);
    signal grp        : group_array_t;

    -- Grid position of corner k of this cell/half (k = 0, 1, 2 -> a, b, c;
    -- 3 = the 4th cell corner, only used for the inside check)
    function corner_ji(cj, ci : unsigned(4 downto 0); hf : std_logic; k : integer)
        return unsigned is                                  -- returns j & i
        variable dj, di : integer;
    begin
        if hf = '0' then
            case k is when 0 => dj := 0; di := 0;  when 1 => dj := 0; di := 1;
                      when 2 => dj := 1; di := 0;  when others => dj := 1; di := 1; end case;
        else
            case k is when 0 => dj := 0; di := 1;  when 1 => dj := 1; di := 1;
                      when 2 => dj := 1; di := 0;  when others => dj := 1; di := 1; end case;
        end if;
        return (cj + dj) & (ci + di);
    end function;

    function min3(a, b, c3 : signed) return signed is
    begin
        if a <= b and a <= c3 then return a; elsif b <= c3 then return b; else return c3; end if;
    end function;
    function max3(a, b, c3 : signed) return signed is
    begin
        if a >= b and a >= c3 then return a; elsif b >= c3 then return b; else return c3; end if;
    end function;
begin

    g_addr <= corner_ji(j, i, '0', ck);                      -- cell corners (half 0 order)
    v_addr <= layer & corner_ji(j, i, half, ck);
    n_addr <= j & i & half;

    -- ---- front end ----
    process (clock)
        variable dx1, dy1, dx2, dy2 : signed(15 downto 0);
        variable dz1, dz2           : signed(31 downto 0);
        variable xmin, xmax         : signed(COORD_W - 1 downto 0);
        variable ylo, yhi           : signed(COORD_W - 1 downto 0);
        variable ry1, rz2           : fix_t;
        variable dot                : signed(63 downto 0);
        variable lit                : signed(79 downto 0);
        variable shade              : unsigned(31 downto 0);
        variable r8, g8, b8         : unsigned(15 downto 0);
    begin
        if rising_edge(clock) then
            div_valid <= '0';
            if reset = '1' then
                state      <= IDLE;
                front_done <= '1';
            else
                case state is
                    when IDLE =>
                        if start = '1' then
                            layer <= '0'; j <= (others => '0'); i <= (others => '0');
                            ck <= 0; issued <= 0; front_done <= '0';
                            state <= CELL_ADDR;
                        end if;

                    -- 4 corner inside bits of this cell
                    when CELL_ADDR =>
                        if ck = 0 then all_in <= '1'; end if;
                        state <= CELL_WAIT;

                    when CELL_WAIT =>
                        if g_data(24) = '0' then all_in <= '0'; end if;
                        if ck = 3 then
                            ck   <= 0;
                            half <= '0';
                            if all_in = '1' and g_data(24) = '1' then state <= VERT_RD;
                            else state <= NEXT_CELL; end if;
                        else
                            ck    <= ck + 1;
                            state <= CELL_ADDR;
                        end if;

                    -- 3 corner vertices (ck = 0..2), then the normal (ck = 3)
                    when VERT_RD =>
                        state <= VERT_WAIT;

                    when VERT_WAIT =>
                        if ck < 3 then
                            c(ck) <= unpack_vert(v_data);
                            ck    <= ck + 1;
                            state <= VERT_RD;
                        else
                            nx <= resize(signed(n_data(35 downto 24)), 32);
                            ny <= resize(signed(n_data(23 downto 12)), 32);
                            if layer = '1' then
                                nz <= -resize(signed(n_data(11 downto 0)), 32);   -- back: mirror z
                            else
                                nz <=  resize(signed(n_data(11 downto 0)), 32);
                            end if;
                            ck    <= 0;
                            state <= CALC_AREA;
                        end if;

                    when CALC_AREA =>
                        if c(0).valid = '0' or c(1).valid = '0' or c(2).valid = '0' then
                            state <= NEXT_HALF;
                        else
                            area <= resize((resize(c(1).sx, 16) - c(0).sx) * (resize(c(2).sy, 16) - c(0).sy)
                                         - (resize(c(2).sx, 16) - c(0).sx) * (resize(c(1).sy, 16) - c(0).sy), 32);
                            state <= ORIENT;
                        end if;

                    when ORIENT =>
                        flip <= '0';
                        if area = 0 then
                            state <= NEXT_HALF;                     -- zero-area sliver
                        else
                            if area < 0 then                         -- make it counter-clockwise
                                c(1) <= c(2);
                                c(2) <= c(1);
                                area <= -area;
                                flip <= '1';
                            end if;
                            state <= CLIP;
                        end if;

                    when CLIP =>
                        xmin := min3(c(0).sx, c(1).sx, c(2).sx);
                        xmax := max3(c(0).sx, c(1).sx, c(2).sx);
                        ylo  := min3(c(0).sy, c(1).sy, c(2).sy);
                        yhi  := max3(c(0).sy, c(1).sy, c(2).sy);
                        if xmin < 0 then xmin := (others => '0'); end if;
                        if ylo  < 0 then ylo  := (others => '0'); end if;
                        if xmax > SCREEN_W - 1 then xmax := to_signed(SCREEN_W - 1, COORD_W); end if;
                        if yhi  > SCREEN_H - 1 then yhi  := to_signed(SCREEN_H - 1, COORD_W); end if;
                        if xmin > xmax or ylo > yhi or issued = MAX_TRIS then
                            state <= NEXT_HALF;                      -- off screen (or RAM full)
                        else
                            ymin <= unsigned(ylo(8 downto 0));
                            ymax <= unsigned(yhi(8 downto 0));
                            -- depth plane numerators (Cramer's rule)
                            dx1 := resize(c(1).sx, 16) - c(0).sx;  dy1 := resize(c(1).sy, 16) - c(0).sy;
                            dx2 := resize(c(2).sx, 16) - c(0).sx;  dy2 := resize(c(2).sy, 16) - c(0).sy;
                            dz1 := resize(c(1).z, 32) - c(0).z;    dz2 := resize(c(2).z, 32) - c(0).z;
                            numx <= resize(dz1 * dy2 - dz2 * dy1, DIV_NUMER_W);
                            numy <= resize(dx1 * dz2 - dx2 * dz1, DIV_NUMER_W);
                            -- shade, step 1: rotate the normal about Y
                            rx1 <=  fmul(nx, ca) + fmul(nz, sa);
                            rz1 <= -fmul(nx, sa) + fmul(nz, ca);
                            state <= SHADE1;
                        end if;

                    -- shade, step 2: rotate about X, |n . L|, colour
                    when SHADE1 =>
                        ry1 := fmul(ny, cb) - fmul(rz1, sb);
                        rz2 := fmul(ny, sb) + fmul(rz1, cb);
                        dot := resize(rx1 * to_signed(77, 32) + ry1 * to_signed(128, 32)
                                      + rz2 * to_signed(-205, 32), 64);
                        if dot < 0 then dot := -dot; end if;
                        -- shade = AMBIENT + DIFFUSE * |n . L| / (1024 * 256)
                        lit   := shift_right(dot * to_signed(191, 16), NORM_FRAC + 8);
                        shade := 64 + unsigned(lit(31 downto 0));
                        if shade > 255 then shade := to_unsigned(255, 32); end if;
                        r8 := resize(unsigned(OBJ_COLOR(23 downto 16)) * shade(7 downto 0), 16);
                        g8 := resize(unsigned(OBJ_COLOR(15 downto 8))  * shade(7 downto 0), 16);
                        b8 := resize(unsigned(OBJ_COLOR(7 downto 0))   * shade(7 downto 0), 16);
                        -- RGB888 -> RGB686 (pixel_pkg.pack686): R[7:2] G[7:0] B[7:2]
                        color <= std_logic_vector(r8(15 downto 10)) & std_logic_vector(g8(15 downto 8))
                                 & std_logic_vector(b8(15 downto 10));
                        state <= SHADE2;

                    when SHADE2 =>
                        state <= ISSUE_X;

                    when ISSUE_X =>
                        div_valid <= '1';
                        div_numer <= numx;
                        div_denom <= area;
                        div_tag   <= color & std_logic_vector(make_id(layer, j, i, half, flip))
                                     & std_logic_vector(ymax) & std_logic_vector(ymin) & '0';
                        state     <= ISSUE_Y;

                    when ISSUE_Y =>
                        div_valid <= '1';
                        div_numer <= numy;
                        div_denom <= area;
                        div_tag   <= color & std_logic_vector(make_id(layer, j, i, half, flip))
                                     & std_logic_vector(ymax) & std_logic_vector(ymin) & '1';
                        issued    <= issued + 1;
                        state     <= NEXT_HALF;

                    when NEXT_HALF =>
                        ck <= 0;
                        if half = '0' then
                            half  <= '1';
                            state <= VERT_RD;
                        else
                            state <= NEXT_CELL;
                        end if;

                    when NEXT_CELL =>
                        ck    <= 0;
                        state <= CELL_ADDR;
                        if i = GRID - 2 then
                            i <= (others => '0');
                            if j = GRID - 2 then
                                j <= (others => '0');
                                if layer = '1' then
                                    front_done <= '1';
                                    state      <= WAIT_DONE;
                                else
                                    layer <= '1';
                                end if;
                            else
                                j <= j + 1;
                            end if;
                        else
                            i <= i + 1;
                        end if;

                    when WAIT_DONE =>
                        if written = issued then state <= IDLE; end if;
                end case;
            end if;
        end if;
    end process;

    -- ---- collector ----
    process (clock)
        variable t  : tri_t;
        variable gi : integer range 0 to NGROUPS - 1;
    begin
        if rising_edge(clock) then
            t_we <= '0';
            done <= '0';
            if reset = '1' or (start = '1' and state = IDLE) then
                written <= 0;
                grp     <= (others => GROUP_EMPTY);
            else
                if div_done = '1' then
                    if div_tag_out(0) = '0' then
                        dzdx_hold <= div_q(SLOPE_W - 1 downto 0);
                    else
                        t.ymin  := unsigned(div_tag_out(9 downto 1));
                        t.ymax  := unsigned(div_tag_out(18 downto 10));
                        t.id    := unsigned(div_tag_out(31 downto 19));
                        t.color := div_tag_out(51 downto 32);
                        t.dzdx  := dzdx_hold;
                        t.dzdy  := div_q(SLOPE_W - 1 downto 0);
                        t_we    <= '1';
                        t_addr  <= to_unsigned(written, TRI_AW);
                        t_data  <= pack_tri(t);
                        -- group = layer * 31 + j  (id: [12] layer, [11:7] j)
                        gi := to_integer(t.id(11 downto 7));
                        if t.id(12) = '1' then gi := gi + GRID - 1; end if;
                        if grp(gi).count = 0 then grp(gi).first <= to_unsigned(written, TRI_AW); end if;
                        grp(gi).count <= grp(gi).count + 1;
                        if signed('0' & t.ymin) < grp(gi).ymin then grp(gi).ymin <= signed("00" & t.ymin); end if;
                        if signed('0' & t.ymax) > grp(gi).ymax then grp(gi).ymax <= signed("00" & t.ymax); end if;
                        written <= written + 1;
                    end if;
                end if;
                if front_done = '1' and state = WAIT_DONE and written = issued then
                    done <= '1';
                end if;
            end if;
        end if;
    end process;

    groups    <= grp;
    tri_count <= to_unsigned(written, TRI_AW);

end architecture rtl;
