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
-- FSM:  per cell: C_ADDR <-> C_WAIT (4 corners)
--       -> drawn?  no: ZERO (write half 0 and 1 as 0)
--                  yes, per half: CROSS -> NORM -> SQ_ISSUE -> SQ_WAIT
--                       -> DIV_ISSUE (3 clocks) -> DIV_WAIT (3 results)
--                       -> WRITE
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
    type state_t is (IDLE, C_ADDR, C_WAIT, ZERO0, ZERO1, CROSS, NORM,
                     SQ_ISSUE, SQ_WAIT, DIV_ISSUE, DIV_WAIT, WRITE, NEXT_CELL, FINISH);
    signal state : state_t;

    signal j, i   : integer range 0 to GRID - 1;
    signal ck     : integer range 0 to 3;                    -- corner being read
    signal half   : integer range 0 to 1;
    signal all_in : std_logic;

    type h4_t is array (0 to 3) of signed(31 downto 0);     -- corner heights (Q16.16)
    signal h      : h4_t;

    type v3_t is array (0 to 2) of signed(47 downto 0);
    signal n      : v3_t;                                    -- cross product
    signal nn     : unsigned(SQRT_IN_W - 1 downto 0);
    signal len    : unsigned(SQRT_OUT_W - 1 downto 0);
    signal dk     : integer range 0 to 3;                    -- divides issued / collected
    type c3_t is array (0 to 2) of signed(NORM_W - 1 downto 0);
    signal comp   : c3_t;

    -- Corner ck of cell (j, i): 0 = (j, i), 1 = (j, i+1), 2 = (j+1, i), 3 = (j+1, i+1)
    function corner_addr(jj, ii, c : integer) return unsigned is
    begin
        return to_unsigned((jj + c / 2) * GRID + ii + c mod 2, GRID_AW);
    end function;
begin

    g_addr <= corner_addr(j, i, ck);

    process (clock)
        -- corner indices (into h and the column/row offsets) for this half
        variable ca, cb, cc     : integer range 0 to 3;
        variable ax, ay, az     : signed(47 downto 0);
        variable bx, by, bz     : signed(47 downto 0);
        variable qx, qy, qz     : signed(47 downto 0);
        variable u0, u1, u2     : signed(47 downto 0);
        variable w0, w1, w2     : signed(47 downto 0);
        variable sq             : signed(95 downto 0);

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
        if rising_edge(clock) then
            n_we      <= '0';
            sq_valid  <= '0';
            div_valid <= '0';
            done      <= '0';
            if reset = '1' then
                state <= IDLE;
            else
                case state is
                    when IDLE =>
                        if start = '1' then
                            j <= 0; i <= 0; ck <= 0;
                            state <= C_ADDR;
                        end if;

                    when C_ADDR =>
                        if ck = 0 then all_in <= '1'; end if;
                        state <= C_WAIT;

                    when C_WAIT =>
                        if g_data(24) = '0' then all_in <= '0'; end if;
                        h(ck) <= resize(signed(g_data(23 downto 0)), 32);
                        if ck = 3 then
                            ck   <= 0;
                            half <= 0;
                            if all_in = '1' and g_data(24) = '1' then state <= CROSS;
                            else state <= ZERO0; end if;
                        else
                            ck    <= ck + 1;
                            state <= C_ADDR;
                        end if;

                    when ZERO0 =>
                        n_we   <= '1';
                        n_addr <= to_unsigned(j * 64 + i * 2, NORM_AW);
                        n_data <= (others => '0');
                        state  <= ZERO1;

                    when ZERO1 =>
                        n_we   <= '1';
                        n_addr <= to_unsigned(j * 64 + i * 2 + 1, NORM_AW);
                        n_data <= (others => '0');
                        state  <= NEXT_CELL;

                    -- Same corner order as tri_corners() with flip = 0
                    when CROSS =>
                        if half = 0 then ca := 0; cb := 1; cc := 2;
                        else             ca := 1; cb := 3; cc := 2; end if;
                        obj(ca, h, ax, ay, az);
                        obj(cb, h, bx, by, bz);
                        obj(cc, h, qx, qy, qz);
                        u0 := bx - ax;  u1 := by - ay;  u2 := bz - az;
                        w0 := qx - ax;  w1 := qy - ay;  w2 := qz - az;
                        n(0) <= resize(u1 * w2 - u2 * w1, 48);
                        n(1) <= resize(u2 * w0 - u0 * w2, 48);
                        n(2) <= resize(u0 * w1 - u1 * w0, 48);
                        state <= NORM;

                    when NORM =>
                        sq := n(0) * n(0) + n(1) * n(1) + n(2) * n(2);
                        nn <= unsigned(sq(SQRT_IN_W - 1 downto 0));
                        state <= SQ_ISSUE;

                    when SQ_ISSUE =>
                        sq_valid    <= '1';
                        sq_radicand <= nn;
                        state       <= SQ_WAIT;

                    when SQ_WAIT =>
                        if sq_done = '1' then
                            len <= sq_root;
                            dk  <= 0;
                            if sq_root = 0 then
                                comp  <= (others => (others => '0'));  -- degenerate
                                state <= WRITE;
                            else
                                state <= DIV_ISSUE;
                            end if;
                        end if;

                    -- n_k * 1024 / len for k = 0, 1, 2 on consecutive clocks
                    when DIV_ISSUE =>
                        div_valid <= '1';
                        div_numer <= resize(shift_left(n(dk), NORM_FRAC), DIV_NUMER_W);
                        div_denom <= signed(resize(len, DIV_DENOM_W));
                        div_tag   <= std_logic_vector(to_unsigned(dk, DIV_TAG_W));
                        if dk = 2 then dk <= 0; state <= DIV_WAIT; else dk <= dk + 1; end if;

                    when DIV_WAIT =>
                        if div_done = '1' then
                            comp(dk) <= div_q(NORM_W - 1 downto 0);
                            if dk = 2 then state <= WRITE; else dk <= dk + 1; end if;
                        end if;

                    when WRITE =>
                        n_we   <= '1';
                        n_addr <= to_unsigned(j * 64 + i * 2 + half, NORM_AW);
                        n_data <= std_logic_vector(comp(0)) & std_logic_vector(comp(1))
                                  & std_logic_vector(comp(2));
                        if half = 0 then
                            half  <= 1;
                            state <= CROSS;
                        else
                            state <= NEXT_CELL;
                        end if;

                    when NEXT_CELL =>
                        state <= C_ADDR;
                        if i = GRID - 2 then
                            i <= 0;
                            if j = GRID - 2 then state <= FINISH; else j <= j + 1; end if;
                        else
                            i <= i + 1;
                        end if;

                    when FINISH =>
                        done  <= '1';
                        state <= IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
