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
-- FSM (two-process):  S_IDLE -> S_BBOX (stream outline, min/max)
--       -> S_SHIFT_UP (grow cell size) -> S_PARAMS -> per vertex:
--       S_PREV_ADDR -> S_PREV_WAIT (last point) -> S_EDGES (stream all
--       points, toggle on crossings) -> S_WRITE -> next vertex ... -> S_FINISH.
--       S_CLEAR: < 3 points.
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

    type state_t is (S_IDLE, S_BBOX, S_SHIFT_UP, S_PARAMS, S_PREV_ADDR, S_PREV_WAIT,
                     S_EDGES, S_WRITE, S_CLEAR, S_FINISH);
    signal state, state_c : state_t;

    signal n, n_c             : integer range 0 to MAX_OUTLINE;
    signal rk, rk_c           : integer range 0 to MAX_OUTLINE;    -- address being read
    signal dv, dv_c           : std_logic;                         -- ol_data valid this clock
    signal minx, minx_c, maxx, maxx_c : integer range -2048 to 2047;
    signal miny, miny_c, maxy, maxy_c : integer range -2048 to 2047;
    signal s, s_c             : integer range 0 to 7;              -- cell size 2^s
    signal x0_r, x0_c, y0_r, y0_c : integer range -2048 to 2047;
    signal cx_r, cx_c, cy_r, cy_c : integer range -2048 to 2047;
    signal v, v_c             : integer range 0 to GRID * GRID - 1;
    signal gx, gx_c, gy, gy_c : integer range -4096 to 4095;       -- this vertex, px
    signal prev_x, prev_x_c   : integer range -2048 to 2047;
    signal prev_y, prev_y_c   : integer range -2048 to 2047;
    signal inside, inside_c   : std_logic;
    -- registered outputs
    signal d_we_r, d_we_c     : std_logic;
    signal d_addr_r, d_addr_c : unsigned(GRID_AW - 1 downto 0);
    signal d_data_r, d_data_c : unsigned(DIST_W - 1 downto 0);
    signal done_r, done_c     : std_logic;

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

    ol_addr <= to_unsigned(n - 1, OUTLINE_AW) when state = S_PREV_ADDR
               else to_unsigned(rk mod MAX_OUTLINE, OUTLINE_AW);

    clocked_process : process (clock, reset)
    begin
        if (reset = '1') then
            state    <= S_IDLE;
            n        <= 0;
            rk       <= 0;
            dv       <= '0';
            minx     <= 0;  maxx <= 0;  miny <= 0;  maxy <= 0;
            s        <= 0;
            x0_r     <= 0;  y0_r <= 0;  cx_r <= 0;  cy_r <= 0;
            v        <= 0;
            gx       <= 0;  gy <= 0;
            prev_x   <= 0;  prev_y <= 0;
            inside   <= '0';
            d_we_r   <= '0';
            d_addr_r <= (others => '0');
            d_data_r <= (others => '0');
            done_r   <= '0';
        elsif (rising_edge(clock)) then
            state    <= state_c;
            n        <= n_c;
            rk       <= rk_c;
            dv       <= dv_c;
            minx     <= minx_c;  maxx <= maxx_c;  miny <= miny_c;  maxy <= maxy_c;
            s        <= s_c;
            x0_r     <= x0_c;  y0_r <= y0_c;  cx_r <= cx_c;  cy_r <= cy_c;
            v        <= v_c;
            gx       <= gx_c;  gy <= gy_c;
            prev_x   <= prev_x_c;  prev_y <= prev_y_c;
            inside   <= inside_c;
            d_we_r   <= d_we_c;
            d_addr_r <= d_addr_c;
            d_data_r <= d_data_c;
            done_r   <= done_c;
        end if;
    end process clocked_process;

    fsm_process : process (start, ol_count, ol_data, state, n, rk, dv, minx,
                           maxx, miny, maxy, s, x0_r, y0_r, cx_r, cy_r, v,
                           gx, gy, prev_x, prev_y, inside, d_addr_r, d_data_r)
        variable xi, yi, xj, yj : integer range -2048 to 2047;
        variable lhs, rhs       : integer;
        variable span           : integer;
        variable cross          : boolean;
    begin
        -- defaults: hold every register, no pulses
        state_c  <= state;
        n_c      <= n;
        rk_c     <= rk;
        dv_c     <= '0';
        minx_c   <= minx;  maxx_c <= maxx;  miny_c <= miny;  maxy_c <= maxy;
        s_c      <= s;
        x0_c     <= x0_r;  y0_c <= y0_r;  cx_c <= cx_r;  cy_c <= cy_r;
        v_c      <= v;
        gx_c     <= gx;  gy_c <= gy;
        prev_x_c <= prev_x;  prev_y_c <= prev_y;
        inside_c <= inside;
        d_we_c   <= '0';
        d_addr_c <= d_addr_r;
        d_data_c <= d_data_r;
        done_c   <= '0';

        case state is
            when S_IDLE =>
                if (start = '1') then
                    n_c    <= to_integer(ol_count);
                    rk_c   <= 0;
                    v_c    <= 0;
                    minx_c <= 2047;  maxx_c <= -2048;
                    miny_c <= 2047;  maxy_c <= -2048;
                    if (ol_count < 3) then
                        x0_c <= 0;  y0_c <= 0;  cx_c <= 0;  cy_c <= 0;  s_c <= 0;
                        state_c <= S_CLEAR;
                    else
                        state_c <= S_BBOX;
                    end if;
                end if;

            -- Stream every outline point once; data arrives 1 clock after
            -- its address.
            when S_BBOX =>
                if (rk < n) then
                    rk_c <= rk + 1;
                    dv_c <= '1';
                end if;
                if (dv = '1') then
                    if (ox(ol_data) < minx) then minx_c <= ox(ol_data); end if;
                    if (ox(ol_data) > maxx) then maxx_c <= ox(ol_data); end if;
                    if (oy(ol_data) < miny) then miny_c <= oy(ol_data); end if;
                    if (oy(ol_data) > maxy) then maxy_c <= oy(ol_data); end if;
                end if;
                if (rk = n and dv = '0') then
                    s_c     <= 0;
                    state_c <= S_SHIFT_UP;
                end if;

            -- Smallest cell size 2^s with 31 * 2^s >= the larger side
            when S_SHIFT_UP =>
                span := maxx - minx;
                if (maxy - miny > span) then span := maxy - miny; end if;
                if (sl(GRID - 1, s) < span) then
                    s_c <= s + 1;
                else
                    state_c <= S_PARAMS;
                end if;

            when S_PARAMS =>
                -- (a + b) >> 1 is floor, like C's arithmetic shift
                cx_c    <= to_integer(shift_right(to_signed(minx + maxx, 13), 1));
                cy_c    <= to_integer(shift_right(to_signed(miny + maxy, 13), 1));
                state_c <= S_PREV_ADDR;

            -- Start of a vertex: grid position, then read the last outline
            -- point (the "previous" point of edge 0)
            when S_PREV_ADDR =>
                x0_c    <= cx_r - (sl(GRID - 1, s)) / 2;
                y0_c    <= cy_r - (sl(GRID - 1, s)) / 2;
                state_c <= S_PREV_WAIT;

            when S_PREV_WAIT =>
                gx_c     <= x0_r + sl(v mod GRID, s);
                gy_c     <= y0_r + sl(v / GRID, s);
                prev_x_c <= ox(ol_data);
                prev_y_c <= oy(ol_data);
                inside_c <= '0';
                rk_c     <= 0;
                state_c  <= S_EDGES;

            -- Edge from prev (j) to the streamed point (i)
            when S_EDGES =>
                if (rk < n) then
                    rk_c <= rk + 1;
                    dv_c <= '1';
                end if;
                if (dv = '1') then
                    xi := ox(ol_data);  yi := oy(ol_data);
                    xj := prev_x;       yj := prev_y;
                    if ((yi > gy) /= (yj > gy)) then
                        lhs := (gx - xi) * (yj - yi);
                        rhs := (xj - xi) * (gy - yi);
                        if (yj > yi) then cross := lhs < rhs; else cross := lhs > rhs; end if;
                        if cross then inside_c <= not inside; end if;
                    end if;
                    prev_x_c <= xi;
                    prev_y_c <= yi;
                end if;
                if (rk = n and dv = '0') then
                    state_c <= S_WRITE;
                end if;

            when S_WRITE =>
                d_we_c   <= '1';
                d_addr_c <= to_unsigned(v, GRID_AW);
                if (inside = '1') then d_data_c <= DIST_INF; else d_data_c <= (others => '0'); end if;
                if (v = GRID * GRID - 1) then
                    state_c <= S_FINISH;
                else
                    v_c     <= v + 1;
                    state_c <= S_PREV_ADDR;
                end if;

            when S_CLEAR =>
                d_we_c   <= '1';
                d_addr_c <= to_unsigned(v, GRID_AW);
                d_data_c <= (others => '0');
                if (v = GRID * GRID - 1) then state_c <= S_FINISH; else v_c <= v + 1; end if;

            when S_FINISH =>
                done_c  <= '1';
                state_c <= S_IDLE;

            when OTHERS =>
                state_c <= S_IDLE;
        end case;
    end process fsm_process;

    d_we   <= d_we_r;
    d_addr <= d_addr_r;
    d_data <= d_data_r;
    done   <= done_r;
    x0    <= to_signed(x0_r, COORD_W);
    y0    <= to_signed(y0_r, COORD_W);
    cx    <= to_signed(cx_r, COORD_W);
    cy    <= to_signed(cy_r, COORD_W);
    shift <= to_unsigned(s, 3);

end architecture rtl;
