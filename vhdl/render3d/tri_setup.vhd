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
-- Two-process: fsm_process (front end) and collect_process (collector)
-- compute next values *_c; clocked_process registers both.
--
-- Front-end FSM:
--   S_CELL_ADDR <-> S_CELL_WAIT (4 corners) -> not all inside: S_NEXT_CELL
--   -> per half: S_VERT_RD <-> S_VERT_WAIT (3 corners + normal) -> S_CALC_AREA
--   -> S_ORIENT -> S_CLIP -> S_SHADE1 -> S_SHADE2 -> S_SHADE3 -> S_SHADE4
--   -> S_ISSUE_X -> S_ISSUE_Y -> S_NEXT_HALF -> ... -> S_WAIT_DONE (until
--   every entry is written)
--
-- Shading is split over S_SHADE1..4 (one multiply level per clock) so it
-- meets the 100 MHz clock; done in one clock it took ~21 ns.  Same maths,
-- same result as tri_setup.c.  The object colour comes in on `rgb` (picked
-- per shape by render3d; default PALETTE(0)).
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
        done        : out std_logic;
        -- object colour (RGB888) for this shape
        rgb         : in  std_logic_vector(23 downto 0) := PALETTE(0)
    );
end entity tri_setup;

architecture rtl of tri_setup is
    type state_t is (S_IDLE, S_CELL_ADDR, S_CELL_WAIT, S_VERT_RD, S_VERT_WAIT,
                     S_CALC_AREA, S_ORIENT, S_CLIP, S_SHADE1, S_SHADE2, S_SHADE3,
                     S_SHADE4, S_ISSUE_X, S_ISSUE_Y, S_NEXT_HALF, S_NEXT_CELL, S_WAIT_DONE);
    signal state, state_c : state_t;

    -- front end
    signal layer, layer_c       : std_logic;
    signal j, j_c, i, i_c       : unsigned(4 downto 0);
    signal half, half_c         : std_logic;
    signal ck, ck_c             : integer range 0 to 3;              -- corner / read index
    signal all_in, all_in_c     : std_logic;

    type vert3_t is array (0 to 2) of vert_t;
    signal c, c_c               : vert3_t;                           -- corners a, b, c
    signal nx, nx_c, ny, ny_c, nz, nz_c : fix_t;                     -- normal (Q2.10 in a fix_t)
    signal area, area_c         : signed(31 downto 0);
    signal flip, flip_c         : std_logic;
    signal ymin, ymin_c, ymax, ymax_c : unsigned(8 downto 0);
    signal numx, numx_c, numy, numy_c : signed(DIV_NUMER_W - 1 downto 0);
    signal rx1, rx1_c, rz1, rz1_c     : fix_t;
    signal ry1, ry1_c, rz2, rz2_c     : fix_t;                       -- S_SHADE1 -> S_SHADE2
    signal dot_abs, dot_abs_c   : signed(63 downto 0);               -- S_SHADE2 -> S_SHADE3
    signal shade8, shade8_c     : unsigned(7 downto 0);              -- S_SHADE3 -> S_SHADE4
    signal color, color_c       : std_logic_vector(19 downto 0);
    signal issued, issued_c     : integer range 0 to MAX_TRIS;
    signal front_done, front_done_c : std_logic;
    signal div_valid_r, div_valid_c : std_logic;
    signal div_numer_r, div_numer_c : signed(DIV_NUMER_W - 1 downto 0);
    signal div_denom_r, div_denom_c : signed(DIV_DENOM_W - 1 downto 0);
    signal div_tag_r, div_tag_c     : std_logic_vector(DIV_TAG_W - 1 downto 0);

    -- collector
    -- +1 headroom for delta-cycle values in simulation (see transform.vhd)
    signal written, written_c   : integer range 0 to MAX_TRIS + 1;
    signal dzdx_hold, dzdx_hold_c : signed(SLOPE_W - 1 downto 0);
    signal grp, grp_c           : group_array_t;
    signal t_we_r, t_we_c       : std_logic;
    signal t_addr_r, t_addr_c   : unsigned(TRI_AW - 1 downto 0);
    signal t_data_r, t_data_c   : std_logic_vector(TRI_DW - 1 downto 0);
    signal done_r, done_c       : std_logic;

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

    clocked_process : process (clock, reset)
    begin
        if (reset = '1') then
            state       <= S_IDLE;
            layer       <= '0';
            j           <= (others => '0');  i <= (others => '0');
            half        <= '0';
            ck          <= 0;
            all_in      <= '0';
            c           <= (others => VERT_NONE);
            nx <= (others => '0');  ny <= (others => '0');  nz <= (others => '0');
            area        <= (others => '0');
            flip        <= '0';
            ymin        <= (others => '0');  ymax <= (others => '0');
            numx        <= (others => '0');  numy <= (others => '0');
            rx1         <= (others => '0');  rz1 <= (others => '0');
            ry1         <= (others => '0');  rz2 <= (others => '0');
            dot_abs     <= (others => '0');
            shade8      <= (others => '0');
            color       <= (others => '0');
            issued      <= 0;
            front_done  <= '1';
            div_valid_r <= '0';
            div_numer_r <= (others => '0');
            div_denom_r <= (others => '0');
            div_tag_r   <= (others => '0');
            written     <= 0;
            dzdx_hold   <= (others => '0');
            grp         <= (others => GROUP_EMPTY);
            t_we_r      <= '0';
            t_addr_r    <= (others => '0');
            t_data_r    <= (others => '0');
            done_r      <= '0';
        elsif (rising_edge(clock)) then
            state       <= state_c;
            layer       <= layer_c;
            j           <= j_c;  i <= i_c;
            half        <= half_c;
            ck          <= ck_c;
            all_in      <= all_in_c;
            c           <= c_c;
            nx <= nx_c;  ny <= ny_c;  nz <= nz_c;
            area        <= area_c;
            flip        <= flip_c;
            ymin        <= ymin_c;  ymax <= ymax_c;
            numx        <= numx_c;  numy <= numy_c;
            rx1         <= rx1_c;  rz1 <= rz1_c;
            ry1         <= ry1_c;  rz2 <= rz2_c;
            dot_abs     <= dot_abs_c;
            shade8      <= shade8_c;
            color       <= color_c;
            issued      <= issued_c;
            front_done  <= front_done_c;
            div_valid_r <= div_valid_c;
            div_numer_r <= div_numer_c;
            div_denom_r <= div_denom_c;
            div_tag_r   <= div_tag_c;
            written     <= written_c;
            dzdx_hold   <= dzdx_hold_c;
            grp         <= grp_c;
            t_we_r      <= t_we_c;
            t_addr_r    <= t_addr_c;
            t_data_r    <= t_data_c;
            done_r      <= done_c;
        end if;
    end process clocked_process;

    -- ---- front end ----
    fsm_process : process (start, ca, sa, cb, sb, g_data, v_data, n_data, state,
                           layer, j, i, half, ck, all_in, c, nx, ny, nz,
                           area, flip, ymin, ymax, numx, numy, rx1, rz1,
                           ry1, rz2, dot_abs, shade8, rgb, color, issued, front_done, div_numer_r,
                           div_denom_r, div_tag_r, written)
        variable dx1, dy1, dx2, dy2 : signed(15 downto 0);
        variable dz1, dz2           : signed(31 downto 0);
        variable xmin, xmax         : signed(COORD_W - 1 downto 0);
        variable ylo, yhi           : signed(COORD_W - 1 downto 0);
        variable dot                : signed(63 downto 0);
        variable lit                : signed(79 downto 0);
        variable shade              : unsigned(31 downto 0);
        variable r8, g8, b8         : unsigned(15 downto 0);
    begin
        -- defaults: hold every register, no pulses
        state_c      <= state;
        layer_c      <= layer;
        j_c          <= j;  i_c <= i;
        half_c       <= half;
        ck_c         <= ck;
        all_in_c     <= all_in;
        c_c          <= c;
        nx_c <= nx;  ny_c <= ny;  nz_c <= nz;
        area_c       <= area;
        flip_c       <= flip;
        ymin_c       <= ymin;  ymax_c <= ymax;
        numx_c       <= numx;  numy_c <= numy;
        rx1_c        <= rx1;  rz1_c <= rz1;
        ry1_c        <= ry1;  rz2_c <= rz2;
        dot_abs_c    <= dot_abs;
        shade8_c     <= shade8;
        color_c      <= color;
        issued_c     <= issued;
        front_done_c <= front_done;
        div_valid_c  <= '0';
        div_numer_c  <= div_numer_r;
        div_denom_c  <= div_denom_r;
        div_tag_c    <= div_tag_r;

        case state is
            when S_IDLE =>
                if (start = '1') then
                    layer_c <= '0';  j_c <= (others => '0');  i_c <= (others => '0');
                    ck_c <= 0;  issued_c <= 0;  front_done_c <= '0';
                    state_c <= S_CELL_ADDR;
                end if;

            -- 4 corner inside bits of this cell
            when S_CELL_ADDR =>
                if (ck = 0) then all_in_c <= '1'; end if;
                state_c <= S_CELL_WAIT;

            when S_CELL_WAIT =>
                if (g_data(24) = '0') then all_in_c <= '0'; end if;
                if (ck = 3) then
                    ck_c   <= 0;
                    half_c <= '0';
                    if (all_in = '1' and g_data(24) = '1') then state_c <= S_VERT_RD;
                    else state_c <= S_NEXT_CELL; end if;
                else
                    ck_c    <= ck + 1;
                    state_c <= S_CELL_ADDR;
                end if;

            -- 3 corner vertices (ck = 0..2), then the normal (ck = 3)
            when S_VERT_RD =>
                state_c <= S_VERT_WAIT;

            when S_VERT_WAIT =>
                if (ck < 3) then
                    c_c(ck) <= unpack_vert(v_data);
                    ck_c    <= ck + 1;
                    state_c <= S_VERT_RD;
                else
                    nx_c <= resize(signed(n_data(35 downto 24)), 32);
                    ny_c <= resize(signed(n_data(23 downto 12)), 32);
                    if (layer = '1') then
                        nz_c <= -resize(signed(n_data(11 downto 0)), 32);   -- back: mirror z
                    else
                        nz_c <=  resize(signed(n_data(11 downto 0)), 32);
                    end if;
                    ck_c    <= 0;
                    state_c <= S_CALC_AREA;
                end if;

            when S_CALC_AREA =>
                if (c(0).valid = '0' or c(1).valid = '0' or c(2).valid = '0') then
                    state_c <= S_NEXT_HALF;
                else
                    area_c <= resize((resize(c(1).sx, 16) - c(0).sx) * (resize(c(2).sy, 16) - c(0).sy)
                                   - (resize(c(2).sx, 16) - c(0).sx) * (resize(c(1).sy, 16) - c(0).sy), 32);
                    state_c <= S_ORIENT;
                end if;

            when S_ORIENT =>
                flip_c <= '0';
                if (area = 0) then
                    state_c <= S_NEXT_HALF;                     -- zero-area sliver
                else
                    if (area < 0) then                          -- make it counter-clockwise
                        c_c(1) <= c(2);
                        c_c(2) <= c(1);
                        area_c <= -area;
                        flip_c <= '1';
                    end if;
                    state_c <= S_CLIP;
                end if;

            when S_CLIP =>
                xmin := min3(c(0).sx, c(1).sx, c(2).sx);
                xmax := max3(c(0).sx, c(1).sx, c(2).sx);
                ylo  := min3(c(0).sy, c(1).sy, c(2).sy);
                yhi  := max3(c(0).sy, c(1).sy, c(2).sy);
                if (xmin < 0) then xmin := (others => '0'); end if;
                if (ylo  < 0) then ylo  := (others => '0'); end if;
                if (xmax > SCREEN_W - 1) then xmax := to_signed(SCREEN_W - 1, COORD_W); end if;
                if (yhi  > SCREEN_H - 1) then yhi  := to_signed(SCREEN_H - 1, COORD_W); end if;
                if (xmin > xmax or ylo > yhi or issued = MAX_TRIS) then
                    state_c <= S_NEXT_HALF;                     -- off screen (or RAM full)
                else
                    ymin_c <= unsigned(ylo(8 downto 0));
                    ymax_c <= unsigned(yhi(8 downto 0));
                    -- depth plane numerators (Cramer's rule)
                    dx1 := resize(c(1).sx, 16) - c(0).sx;  dy1 := resize(c(1).sy, 16) - c(0).sy;
                    dx2 := resize(c(2).sx, 16) - c(0).sx;  dy2 := resize(c(2).sy, 16) - c(0).sy;
                    dz1 := resize(c(1).z, 32) - c(0).z;    dz2 := resize(c(2).z, 32) - c(0).z;
                    numx_c <= resize(dz1 * dy2 - dz2 * dy1, DIV_NUMER_W);
                    numy_c <= resize(dx1 * dz2 - dx2 * dz1, DIV_NUMER_W);
                    -- shade, step 1: rotate the normal about Y
                    rx1_c <=  fmul(nx, ca) + fmul(nz, sa);
                    rz1_c <= -fmul(nx, sa) + fmul(nz, ca);
                    state_c <= S_SHADE1;
                end if;

            -- shade, step 2: rotate about X
            when S_SHADE1 =>
                ry1_c   <= fmul(ny, cb) - fmul(rz1, sb);
                rz2_c   <= fmul(ny, sb) + fmul(rz1, cb);
                state_c <= S_SHADE2;

            -- shade, step 3: |n . L|
            when S_SHADE2 =>
                dot := resize(rx1 * to_signed(77, 32) + ry1 * to_signed(128, 32)
                              + rz2 * to_signed(-205, 32), 64);
                if (dot < 0) then dot := -dot; end if;
                dot_abs_c <= dot;
                state_c   <= S_SHADE3;

            -- shade, step 4: brightness
            when S_SHADE3 =>
                -- shade = AMBIENT + DIFFUSE * |n . L| / (1024 * 256)
                lit   := shift_right(dot_abs * to_signed(191, 16), NORM_FRAC + 8);
                shade := 64 + unsigned(lit(31 downto 0));
                if (shade > 255) then shade := to_unsigned(255, 32); end if;
                shade8_c <= shade(7 downto 0);
                state_c  <= S_SHADE4;

            -- shade, step 5: colour = object colour * brightness
            when S_SHADE4 =>
                r8 := unsigned(rgb(23 downto 16)) * shade8;
                g8 := unsigned(rgb(15 downto 8))  * shade8;
                b8 := unsigned(rgb(7 downto 0))   * shade8;
                -- RGB888 -> RGB686 (pixel_pkg.pack686): R[7:2] G[7:0] B[7:2]
                color_c <= std_logic_vector(r8(15 downto 10)) & std_logic_vector(g8(15 downto 8))
                           & std_logic_vector(b8(15 downto 10));
                state_c <= S_ISSUE_X;

            when S_ISSUE_X =>
                div_valid_c <= '1';
                div_numer_c <= numx;
                div_denom_c <= area;
                div_tag_c   <= color & std_logic_vector(make_id(layer, j, i, half, flip))
                               & std_logic_vector(ymax) & std_logic_vector(ymin) & '0';
                state_c     <= S_ISSUE_Y;

            when S_ISSUE_Y =>
                div_valid_c <= '1';
                div_numer_c <= numy;
                div_denom_c <= area;
                div_tag_c   <= color & std_logic_vector(make_id(layer, j, i, half, flip))
                               & std_logic_vector(ymax) & std_logic_vector(ymin) & '1';
                issued_c    <= issued + 1;
                state_c     <= S_NEXT_HALF;

            when S_NEXT_HALF =>
                ck_c <= 0;
                if (half = '0') then
                    half_c  <= '1';
                    state_c <= S_VERT_RD;
                else
                    state_c <= S_NEXT_CELL;
                end if;

            when S_NEXT_CELL =>
                ck_c    <= 0;
                state_c <= S_CELL_ADDR;
                if (i = GRID - 2) then
                    i_c <= (others => '0');
                    if (j = GRID - 2) then
                        j_c <= (others => '0');
                        if (layer = '1') then
                            front_done_c <= '1';
                            state_c      <= S_WAIT_DONE;
                        else
                            layer_c <= '1';
                        end if;
                    else
                        j_c <= j + 1;
                    end if;
                else
                    i_c <= i + 1;
                end if;

            when S_WAIT_DONE =>
                if (written = issued) then state_c <= S_IDLE; end if;

            when OTHERS =>
                state_c <= S_IDLE;
        end case;
    end process fsm_process;

    -- ---- collector ----
    collect_process : process (start, div_done, div_q, div_tag_out, state,
                               issued, front_done, written, dzdx_hold, grp,
                               t_addr_r, t_data_r)
        variable t  : tri_t;
        variable gi : integer range 0 to 2 * GRID - 1;          -- real groups: 0 .. NGROUPS-1
    begin
        -- defaults: hold every register, no pulses
        written_c   <= written;
        dzdx_hold_c <= dzdx_hold;
        grp_c       <= grp;
        t_we_c      <= '0';
        t_addr_c    <= t_addr_r;
        t_data_c    <= t_data_r;
        done_c      <= '0';

        if (start = '1' and state = S_IDLE) then
            written_c <= 0;
            grp_c     <= (others => GROUP_EMPTY);
        else
            if (div_done = '1') then
                if (div_tag_out(0) = '0') then
                    dzdx_hold_c <= div_q(SLOPE_W - 1 downto 0);
                else
                    t.ymin  := unsigned(div_tag_out(9 downto 1));
                    t.ymax  := unsigned(div_tag_out(18 downto 10));
                    t.id    := unsigned(div_tag_out(31 downto 19));
                    t.color := div_tag_out(51 downto 32);
                    t.dzdx  := dzdx_hold;
                    t.dzdy  := div_q(SLOPE_W - 1 downto 0);
                    t_we_c   <= '1';
                    t_addr_c <= to_unsigned(written, TRI_AW);
                    t_data_c <= pack_tri(t);
                    -- group = layer * 31 + j  (id: [12] layer, [11:7] j)
                    gi := to_integer(t.id(11 downto 7));
                    if (t.id(12) = '1') then gi := gi + GRID - 1; end if;
                    -- (gi < NGROUPS always holds for a real entry; the check
                    -- only skips stale tags seen during a delta cycle)
                    if (gi < NGROUPS) then
                        if (grp(gi).count = 0) then grp_c(gi).first <= to_unsigned(written, TRI_AW); end if;
                        grp_c(gi).count <= grp(gi).count + 1;
                        if (signed('0' & t.ymin) < grp(gi).ymin) then grp_c(gi).ymin <= signed("00" & t.ymin); end if;
                        if (signed('0' & t.ymax) > grp(gi).ymax) then grp_c(gi).ymax <= signed("00" & t.ymax); end if;
                    end if;
                    written_c <= written + 1;
                end if;
            end if;
            if (front_done = '1' and state = S_WAIT_DONE and written = issued) then
                done_c <= '1';
            end if;
        end if;
    end process collect_process;

    div_valid <= div_valid_r;
    div_numer <= div_numer_r;
    div_denom <= div_denom_r;
    div_tag   <= div_tag_r;
    t_we      <= t_we_r;
    t_addr    <= t_addr_r;
    t_data    <= t_data_r;
    done      <= done_r;
    groups    <= grp;
    tri_count <= to_unsigned(written, TRI_AW);

end architecture rtl;
