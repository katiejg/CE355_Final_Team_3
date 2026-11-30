library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- inflate_mask -- first half of inflate: bounding box, cell size, grid
-- origin, and which grid vertices are inside the outline.
-- C reference: inflate.c, inflate_build() up to "inside mask".
--
-- Output: the distance RAM gets DIST_INF for inside vertices and 0 for
-- outside ones (the chamfer pass in inflate_height starts from that).
-- Fewer than 3 outline points: everything outside, all parameters 0.
--
-- The inside test is the even-odd crossing test with the divide multiplied
-- out (same as C). Outline points are streamed one per clock.
--
-- FSM:  IDLE -> BBOX (stream outline, min/max) -> SHIFT (grow cell size)
--       -> PARAMS -> per vertex: PREV_ADDR -> PREV_WAIT (last point)
--       -> EDGES (stream all points, toggle on crossings) -> WRITE
--       -> next vertex ... -> FINISH.    CLEAR: < 3 points.
--------------------------------------------------------------------------
entity inflate_mask is
    port (
        clock    : in  std_logic;
        reset    : in  std_logic;
        start    : in  std_logic;
        ol_count : in  unsigned(OUTLINE_AW downto 0);
        -- outline RAM read port (1-clock latency)
        ol_addr  : out unsigned(OUTLINE_AW - 1 downto 0);
        ol_data  : in  std_logic_vector(OUTLINE_DW - 1 downto 0);
        -- grid parameters (valid after done)
        x0, y0   : out signed(COORD_W - 1 downto 0);
        cx, cy   : out signed(COORD_W - 1 downto 0);
        shift    : out unsigned(2 downto 0);
        -- distance RAM write port
        d_we     : out std_logic;
        d_addr   : out unsigned(GRID_AW - 1 downto 0);
        d_data   : out unsigned(DIST_W - 1 downto 0);
        done     : out std_logic
    );
end entity inflate_mask;

architecture rtl of inflate_mask is
    constant DIST_INF : unsigned(DIST_W - 1 downto 0) := (others => '1');

    type state_t is (IDLE, BBOX, SHIFT_UP, PARAMS, PREV_ADDR, PREV_WAIT,
                     EDGES, WRITE, CLEAR, FINISH);
    signal state : state_t;

    signal n            : integer range 0 to MAX_OUTLINE;
    signal rk           : integer range 0 to MAX_OUTLINE;    -- address being read
    signal dv           : std_logic;                         -- ol_data valid this clock
    signal minx, maxx   : integer range -2048 to 2047;
    signal miny, maxy   : integer range -2048 to 2047;
    signal s            : integer range 0 to 7;
    signal x0_r, y0_r   : integer range -2048 to 2047;
    signal cx_r, cy_r   : integer range -2048 to 2047;
    signal v            : integer range 0 to GRID * GRID - 1;
    signal gx, gy       : integer range -4096 to 4095;       -- this vertex, px
    signal prev_x       : integer range -2048 to 2047;
    signal prev_y       : integer range -2048 to 2047;
    signal inside       : std_logic;

    function ox(w : std_logic_vector) return integer is
    begin
        return to_integer(signed(w(23 downto 12)));
    end function;
    function oy(w : std_logic_vector) return integer is
    begin
        return to_integer(signed(w(11 downto 0)));
    end function;
    -- a shifted left by sh: a barrel shift (a power of two with a variable
    -- exponent isn't reliably synthesizable)
    function sl(a, sh : integer) return integer is
    begin
        return to_integer(shift_left(to_signed(a, 16), sh));
    end function;
begin

    ol_addr <= to_unsigned(n - 1, OUTLINE_AW) when state = PREV_ADDR
               else to_unsigned(rk mod MAX_OUTLINE, OUTLINE_AW);

    process (clock)
        variable xi, yi, xj, yj : integer range -2048 to 2047;
        variable lhs, rhs       : integer;
        variable span           : integer;
        variable cross          : boolean;
    begin
        if rising_edge(clock) then
            d_we <= '0';
            done <= '0';
            dv   <= '0';
            if reset = '1' then
                state <= IDLE;
            else
                case state is
                    when IDLE =>
                        if start = '1' then
                            n    <= to_integer(ol_count);
                            rk   <= 0;
                            v    <= 0;
                            minx <= 2047;  maxx <= -2048;
                            miny <= 2047;  maxy <= -2048;
                            if ol_count < 3 then
                                x0_r <= 0; y0_r <= 0; cx_r <= 0; cy_r <= 0; s <= 0;
                                state <= CLEAR;
                            else
                                state <= BBOX;
                            end if;
                        end if;

                    -- Stream every outline point once; data arrives 1 clock
                    -- after its address.
                    when BBOX =>
                        if rk < n then
                            rk <= rk + 1;
                            dv <= '1';
                        end if;
                        if dv = '1' then
                            if ox(ol_data) < minx then minx <= ox(ol_data); end if;
                            if ox(ol_data) > maxx then maxx <= ox(ol_data); end if;
                            if oy(ol_data) < miny then miny <= oy(ol_data); end if;
                            if oy(ol_data) > maxy then maxy <= oy(ol_data); end if;
                        end if;
                        if rk = n and dv = '0' then
                            s     <= 0;
                            state <= SHIFT_UP;
                        end if;

                    -- Smallest cell size 2^s with 31 * 2^s >= the larger side
                    when SHIFT_UP =>
                        span := maxx - minx;
                        if maxy - miny > span then span := maxy - miny; end if;
                        if sl(GRID - 1, s) < span then
                            s <= s + 1;
                        else
                            state <= PARAMS;
                        end if;

                    when PARAMS =>
                        -- (a + b) >> 1 is floor, like C's arithmetic shift
                        cx_r  <= to_integer(shift_right(to_signed(minx + maxx, 13), 1));
                        cy_r  <= to_integer(shift_right(to_signed(miny + maxy, 13), 1));
                        state <= PREV_ADDR;

                    -- Start of a vertex: grid position, then read the last
                    -- outline point (the "previous" point of edge 0)
                    when PREV_ADDR =>
                        x0_r   <= cx_r - (sl(GRID - 1, s)) / 2;
                        y0_r   <= cy_r - (sl(GRID - 1, s)) / 2;
                        state  <= PREV_WAIT;

                    when PREV_WAIT =>
                        gx     <= x0_r + sl(v mod GRID, s);
                        gy     <= y0_r + sl(v / GRID, s);
                        prev_x <= ox(ol_data);
                        prev_y <= oy(ol_data);
                        inside <= '0';
                        rk     <= 0;
                        state  <= EDGES;

                    -- Edge from prev (j) to the streamed point (i)
                    when EDGES =>
                        if rk < n then
                            rk <= rk + 1;
                            dv <= '1';
                        end if;
                        if dv = '1' then
                            xi := ox(ol_data);  yi := oy(ol_data);
                            xj := prev_x;       yj := prev_y;
                            if (yi > gy) /= (yj > gy) then
                                lhs := (gx - xi) * (yj - yi);
                                rhs := (xj - xi) * (gy - yi);
                                if yj > yi then cross := lhs < rhs; else cross := lhs > rhs; end if;
                                if cross then inside <= not inside; end if;
                            end if;
                            prev_x <= xi;
                            prev_y <= yi;
                        end if;
                        if rk = n and dv = '0' then
                            state <= WRITE;
                        end if;

                    when WRITE =>
                        d_we   <= '1';
                        d_addr <= to_unsigned(v, GRID_AW);
                        if inside = '1' then d_data <= DIST_INF; else d_data <= (others => '0'); end if;
                        if v = GRID * GRID - 1 then
                            state <= FINISH;
                        else
                            v     <= v + 1;
                            state <= PREV_ADDR;
                        end if;

                    when CLEAR =>
                        d_we   <= '1';
                        d_addr <= to_unsigned(v, GRID_AW);
                        d_data <= (others => '0');
                        if v = GRID * GRID - 1 then state <= FINISH; else v <= v + 1; end if;

                    when FINISH =>
                        done  <= '1';
                        state <= IDLE;
                end case;
            end if;
        end if;
    end process;

    x0    <= to_signed(x0_r, COORD_W);
    y0    <= to_signed(y0_r, COORD_W);
    cx    <= to_signed(cx_r, COORD_W);
    cy    <= to_signed(cy_r, COORD_W);
    shift <= to_unsigned(s, 3);

end architecture rtl;
