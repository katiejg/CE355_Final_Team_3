library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- normals_gen -- unit face normal of every front-surface triangle, once
-- per shape.  C reference: software/hw_model/normals.c (bit-exact).
--
-- Per cell (j, i): read the 4 corner grid words. If all 4 are inside, for
-- each half: corners in object space (Q4), n = (b - a) x (c - a),
-- len = sqrt(n.n), then n_k = (n_k << 10) / len (3 divides, truncating).
-- Cells not drawn (and degenerate triangles) get a zero normal.
--
-- FSM (two-process):  per cell: S_C_ADDR <-> S_C_WAIT (4 corners)
--       -> drawn?  no: S_ZERO0 -> S_ZERO1 (write half 0 and 1 as 0)
--                  yes, per half: S_CROSS -> S_CROSS2 -> S_NORM -> S_NORM2
--                       -> S_SQ_ISSUE -> S_SQ_WAIT
--                       -> S_DIV_ISSUE (3 clocks) -> S_DIV_WAIT (3 results)
--                       -> S_WRITE
--       -> S_NEXT_CELL -> ... -> S_FINISH
--------------------------------------------------------------------------
entity normals_gen is
    port (
        clock       : in  std_logic;
        reset       : in  std_logic;
        start       : in  std_logic;
        x0, y0      : in  signed(COORD_W - 1 downto 0);
        cx, cy      : in  signed(COORD_W - 1 downto 0);
        shift       : in  unsigned(2 downto 0);
        -- grid RAM read port (1-clock latency)
        g_addr      : out unsigned(GRID_AW - 1 downto 0);
        g_data      : in  std_logic_vector(GRID_DW - 1 downto 0);
        -- square root unit
        sq_valid    : out std_logic;
        sq_radicand : out unsigned(SQRT_IN_W - 1 downto 0);
        sq_done     : in  std_logic;
        sq_root     : in  unsigned(SQRT_OUT_W - 1 downto 0);
        -- shared divider (tag = component index)
        div_valid   : out std_logic;
        div_numer   : out signed(DIV_NUMER_W - 1 downto 0);
        div_denom   : out signed(DIV_DENOM_W - 1 downto 0);
        div_tag     : out std_logic_vector(DIV_TAG_W - 1 downto 0);
        div_done    : in  std_logic;
        div_q       : in  signed(DIV_NUMER_W - 1 downto 0);
        div_tag_out : in  std_logic_vector(DIV_TAG_W - 1 downto 0);
        -- normal RAM write port
        n_we        : out std_logic;
        n_addr      : out unsigned(NORM_AW - 1 downto 0);
        n_data      : out std_logic_vector(NORM_DW - 1 downto 0);
        done        : out std_logic
    );
end entity normals_gen;

architecture rtl of normals_gen is
    type state_t is (S_IDLE, S_C_ADDR, S_C_WAIT, S_ZERO0, S_ZERO1, S_CROSS, S_CROSS2, S_NORM, S_NORM2,
                     S_SQ_ISSUE, S_SQ_WAIT, S_DIV_ISSUE, S_DIV_WAIT, S_WRITE,
                     S_NEXT_CELL, S_FINISH);
    signal state, state_c : state_t;

    signal j, j_c, i, i_c   : integer range 0 to GRID - 1;
    signal ck, ck_c         : integer range 0 to 3;                  -- corner being read
    signal half, half_c     : integer range 0 to 1;
    signal all_in, all_in_c : std_logic;

    type h4_t is array (0 to 3) of signed(31 downto 0);     -- corner heights (Q16.16)
    signal h, h_c           : h4_t;

    type v3_t is array (0 to 2) of signed(47 downto 0);
    -- Edge vectors u = b - a, w = c - a (S_CROSS -> S_CROSS2).  Corners are
    -- grid neighbours, so each component is at most one cell (<= 128 px,
    -- 2^11 in Q4) or one height step (< 2^12 in Q4): 27 bits is plenty and
    -- keeps every product on a single 27x27 DSP block.  Bit-exact with the
    -- 48-bit version (the values are the same, only the width shrinks).
    constant EDGE_W : natural := 27;
    type e3_t is array (0 to 2) of signed(EDGE_W - 1 downto 0);
    signal u, u_c, w, w_c   : e3_t;
    signal n, n_c           : v3_t;                                  -- cross product
    -- Squares of n (S_NORM -> S_NORM2), low SQRT_IN_W bits each: the sum
    -- is only kept to SQRT_IN_W bits, so the low bits of each square are
    -- all it needs (same result as summing the full squares).  Each |n_k|
    -- < 2^25 (u, w < 2^12), so the squares use 27-bit operands.
    type sq3_t is array (0 to 2) of unsigned(SQRT_IN_W - 1 downto 0);
    signal sqp, sqp_c       : sq3_t;
    signal nn, nn_c         : unsigned(SQRT_IN_W - 1 downto 0);
    signal len, len_c       : unsigned(SQRT_OUT_W - 1 downto 0);
    signal dk, dk_c         : integer range 0 to 3;                  -- divides issued / collected
    type c3_t is array (0 to 2) of signed(NORM_W - 1 downto 0);
    signal comp, comp_c     : c3_t;
    -- registered outputs
    signal sq_valid_r, sq_valid_c   : std_logic;
    signal sq_rad_r, sq_rad_c       : unsigned(SQRT_IN_W - 1 downto 0);
    signal div_valid_r, div_valid_c : std_logic;
    signal div_numer_r, div_numer_c : signed(DIV_NUMER_W - 1 downto 0);
    signal div_denom_r, div_denom_c : signed(DIV_DENOM_W - 1 downto 0);
    signal div_tag_r, div_tag_c     : std_logic_vector(DIV_TAG_W - 1 downto 0);
    signal n_we_r, n_we_c           : std_logic;
    signal n_addr_r, n_addr_c       : unsigned(NORM_AW - 1 downto 0);
    signal n_data_r, n_data_c       : std_logic_vector(NORM_DW - 1 downto 0);
    signal done_r, done_c           : std_logic;

    -- Corner ck of cell (j, i): 0 = (j, i), 1 = (j, i+1), 2 = (j+1, i), 3 = (j+1, i+1)
    function corner_addr(jj, ii, c : integer) return unsigned is
    begin
        return to_unsigned((jj + c / 2) * GRID + ii + c mod 2, GRID_AW);
    end function;
begin

    g_addr <= corner_addr(j, i, ck);

    clocked_process : process (clock, reset)
    begin
        if (reset = '1') then
            state       <= S_IDLE;
            j           <= 0;  i <= 0;
            ck          <= 0;
            half        <= 0;
            all_in      <= '0';
            h           <= (others => (others => '0'));
            u           <= (others => (others => '0'));
            w           <= (others => (others => '0'));
            n           <= (others => (others => '0'));
            sqp         <= (others => (others => '0'));
            nn          <= (others => '0');
            len         <= (others => '0');
            dk          <= 0;
            comp        <= (others => (others => '0'));
            sq_valid_r  <= '0';
            sq_rad_r    <= (others => '0');
            div_valid_r <= '0';
            div_numer_r <= (others => '0');
            div_denom_r <= (others => '0');
            div_tag_r   <= (others => '0');
            n_we_r      <= '0';
            n_addr_r    <= (others => '0');
            n_data_r    <= (others => '0');
            done_r      <= '0';
        elsif (rising_edge(clock)) then
            state       <= state_c;
            j           <= j_c;  i <= i_c;
            ck          <= ck_c;
            half        <= half_c;
            all_in      <= all_in_c;
            h           <= h_c;
            u           <= u_c;
            w           <= w_c;
            n           <= n_c;
            sqp         <= sqp_c;
            nn          <= nn_c;
            len         <= len_c;
            dk          <= dk_c;
            comp        <= comp_c;
            sq_valid_r  <= sq_valid_c;
            sq_rad_r    <= sq_rad_c;
            div_valid_r <= div_valid_c;
            div_numer_r <= div_numer_c;
            div_denom_r <= div_denom_c;
            div_tag_r   <= div_tag_c;
            n_we_r      <= n_we_c;
            n_addr_r    <= n_addr_c;
            n_data_r    <= n_data_c;
            done_r      <= done_c;
        end if;
    end process clocked_process;

    fsm_process : process (start, x0, y0, cx, cy, shift, g_data, sq_done,
                           sq_root, div_done, div_q, state, j, i, ck, half,
                           all_in, h, u, w, n, sqp, nn, len, dk, comp, sq_rad_r,
                           div_numer_r, div_denom_r, div_tag_r, n_addr_r,
                           n_data_r)
        -- corner indices (into h and the column/row offsets) for this half
        variable ca, cb, cc     : integer range 0 to 3;
        variable ax, ay, az     : signed(47 downto 0);
        variable bx, by, bz     : signed(47 downto 0);
        variable qx, qy, qz     : signed(47 downto 0);
        variable nk             : signed(EDGE_W - 1 downto 0);
        variable sq             : signed(2 * EDGE_W - 1 downto 0);

        -- Object-space corner c in Q4: x = (x0 + (i << s) - cx) << 4,
        -- y = (cy - (y0 + (j << s))) << 4, z = -(h >> 12)
        procedure obj(c : integer; signal hh : in h4_t;
                      variable x, y, z : out signed(47 downto 0)) is
            variable gi, gj : integer;
        begin
            gi := i + c mod 2;
            gj := j + c / 2;
            x := shift_left(resize(x0, 48) + shift_left(to_signed(gi, 48), to_integer(shift))
                            - resize(cx, 48), 4);
            y := shift_left(resize(cy, 48) - resize(y0, 48)
                            - shift_left(to_signed(gj, 48), to_integer(shift)), 4);
            z := -resize(shift_right(hh(c), 12), 48);
        end procedure;
    begin
        -- defaults: hold every register, no pulses
        state_c     <= state;
        j_c         <= j;  i_c <= i;
        ck_c        <= ck;
        half_c      <= half;
        all_in_c    <= all_in;
        h_c         <= h;
        u_c         <= u;
        w_c         <= w;
        n_c         <= n;
        sqp_c       <= sqp;
        nn_c        <= nn;
        len_c       <= len;
        dk_c        <= dk;
        comp_c      <= comp;
        sq_valid_c  <= '0';
        sq_rad_c    <= sq_rad_r;
        div_valid_c <= '0';
        div_numer_c <= div_numer_r;
        div_denom_c <= div_denom_r;
        div_tag_c   <= div_tag_r;
        n_we_c      <= '0';
        n_addr_c    <= n_addr_r;
        n_data_c    <= n_data_r;
        done_c      <= '0';

        case state is
            when S_IDLE =>
                if (start = '1') then
                    j_c <= 0;  i_c <= 0;  ck_c <= 0;
                    state_c <= S_C_ADDR;
                end if;

            when S_C_ADDR =>
                if (ck = 0) then all_in_c <= '1'; end if;
                state_c <= S_C_WAIT;

            when S_C_WAIT =>
                if (g_data(24) = '0') then all_in_c <= '0'; end if;
                h_c(ck) <= resize(signed(g_data(23 downto 0)), 32);
                if (ck = 3) then
                    ck_c   <= 0;
                    half_c <= 0;
                    if (all_in = '1' and g_data(24) = '1') then state_c <= S_CROSS;
                    else state_c <= S_ZERO0; end if;
                else
                    ck_c    <= ck + 1;
                    state_c <= S_C_ADDR;
                end if;

            when S_ZERO0 =>
                n_we_c   <= '1';
                n_addr_c <= to_unsigned(j * 64 + i * 2, NORM_AW);
                n_data_c <= (others => '0');
                state_c  <= S_ZERO1;

            when S_ZERO1 =>
                n_we_c   <= '1';
                n_addr_c <= to_unsigned(j * 64 + i * 2 + 1, NORM_AW);
                n_data_c <= (others => '0');
                state_c  <= S_NEXT_CELL;

            -- Same corner order as tri_corners() with flip = 0.
            -- Split over two clocks for 100 MHz timing: S_CROSS forms the
            -- edge vectors, S_CROSS2 the cross product (6 multiplies).
            when S_CROSS =>
                if (half = 0) then ca := 0; cb := 1; cc := 2;
                else               ca := 1; cb := 3; cc := 2; end if;
                obj(ca, h, ax, ay, az);
                obj(cb, h, bx, by, bz);
                obj(cc, h, qx, qy, qz);
                u_c(0)  <= resize(bx - ax, EDGE_W);
                u_c(1)  <= resize(by - ay, EDGE_W);
                u_c(2)  <= resize(bz - az, EDGE_W);
                w_c(0)  <= resize(qx - ax, EDGE_W);
                w_c(1)  <= resize(qy - ay, EDGE_W);
                w_c(2)  <= resize(qz - az, EDGE_W);
                state_c <= S_CROSS2;

            when S_CROSS2 =>
                n_c(0)  <= resize(u(1) * w(2), 48) - resize(u(2) * w(1), 48);
                n_c(1)  <= resize(u(2) * w(0), 48) - resize(u(0) * w(2), 48);
                n_c(2)  <= resize(u(0) * w(1), 48) - resize(u(1) * w(0), 48);
                state_c <= S_NORM;

            -- n . n, split over two clocks for 100 MHz timing:
            -- S_NORM squares each component, S_NORM2 adds them.
            when S_NORM =>
                for k in 0 to 2 loop
                    nk := resize(n(k), EDGE_W);
                    sq := nk * nk;
                    sqp_c(k) <= unsigned(sq(SQRT_IN_W - 1 downto 0));
                end loop;
                state_c <= S_NORM2;

            when S_NORM2 =>
                nn_c    <= sqp(0) + sqp(1) + sqp(2);
                state_c <= S_SQ_ISSUE;

            when S_SQ_ISSUE =>
                sq_valid_c <= '1';
                sq_rad_c   <= nn;
                state_c    <= S_SQ_WAIT;

            when S_SQ_WAIT =>
                if (sq_done = '1') then
                    len_c <= sq_root;
                    dk_c  <= 0;
                    if (sq_root = 0) then
                        comp_c  <= (others => (others => '0'));  -- degenerate
                        state_c <= S_WRITE;
                    else
                        state_c <= S_DIV_ISSUE;
                    end if;
                end if;

            -- n_k * 1024 / len for k = 0, 1, 2 on consecutive clocks
            when S_DIV_ISSUE =>
                div_valid_c <= '1';
                div_numer_c <= resize(shift_left(n(dk), NORM_FRAC), DIV_NUMER_W);
                div_denom_c <= signed(resize(len, DIV_DENOM_W));
                div_tag_c   <= std_logic_vector(to_unsigned(dk, DIV_TAG_W));
                if (dk = 2) then dk_c <= 0; state_c <= S_DIV_WAIT; else dk_c <= dk + 1; end if;

            when S_DIV_WAIT =>
                if (div_done = '1') then
                    comp_c(dk) <= div_q(NORM_W - 1 downto 0);
                    if (dk = 2) then state_c <= S_WRITE; else dk_c <= dk + 1; end if;
                end if;

            when S_WRITE =>
                n_we_c   <= '1';
                n_addr_c <= to_unsigned(j * 64 + i * 2 + half, NORM_AW);
                n_data_c <= std_logic_vector(comp(0)) & std_logic_vector(comp(1))
                            & std_logic_vector(comp(2));
                if (half = 0) then
                    half_c  <= 1;
                    state_c <= S_CROSS;
                else
                    state_c <= S_NEXT_CELL;
                end if;

            when S_NEXT_CELL =>
                state_c <= S_C_ADDR;
                if (i = GRID - 2) then
                    i_c <= 0;
                    if (j = GRID - 2) then state_c <= S_FINISH; else j_c <= j + 1; end if;
                else
                    i_c <= i + 1;
                end if;

            when S_FINISH =>
                done_c  <= '1';
                state_c <= S_IDLE;

            when OTHERS =>
                state_c <= S_IDLE;
        end case;
    end process fsm_process;

    sq_valid    <= sq_valid_r;
    sq_radicand <= sq_rad_r;
    div_valid   <= div_valid_r;
    div_numer   <= div_numer_r;
    div_denom   <= div_denom_r;
    div_tag     <= div_tag_r;
    n_we        <= n_we_r;
    n_addr      <= n_addr_r;
    n_data      <= n_data_r;
    done        <= done_r;

end architecture rtl;
