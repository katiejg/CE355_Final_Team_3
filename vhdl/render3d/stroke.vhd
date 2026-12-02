library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- stroke -- closed Catmull-Rom curve through the placed points.
-- C reference: software/hw_model/stroke.c (bit-exact).
--
-- For each point i: read its 4 neighbours (i-1, i, i+1, i+2, wrapping),
-- then write CURVE_STEPS outline points, one per clock:
--     x = (w0*p0 + w1*p1 + w2*p2 + w3*p3) >> SHIFT      (same for y)
-- The weights are exact integers (they sum to 2*STEPS^3), so the only rounding
-- is the final arithmetic shift (floor), as in C.
-- Fewer than 3 points: each point is copied once (step 0 only), as in C.
--
-- FSM (two-process):  S_IDLE -> S_RD_ADDR <-> S_RD_WAIT (4 neighbours)
--       -> S_CALC (CURVE_STEPS outline points) -> back to S_RD_ADDR for the
--       next point, or S_FINISH.
--------------------------------------------------------------------------
entity stroke is
    port (
        clock    : in  std_logic;
        reset    : in  std_logic;
        start    : in  std_logic;
        count    : in  unsigned(5 downto 0);                      -- 0..32 points
        -- point RAM read port (1-clock latency)
        pt_addr  : out unsigned(POINT_AW - 1 downto 0);
        pt_data  : in  std_logic_vector(POINT_DW - 1 downto 0);
        -- outline RAM write port
        ol_we    : out std_logic;
        ol_addr  : out unsigned(OUTLINE_AW - 1 downto 0);
        ol_data  : out std_logic_vector(OUTLINE_DW - 1 downto 0);
        ol_count : out unsigned(OUTLINE_AW downto 0);             -- 0..256
        done     : out std_logic
    );
end entity stroke;

architecture rtl of stroke is
    constant STEPS : integer := CURVE_STEPS;
    constant SHIFT : natural := 1 + 3 * CURVE_STEPS_LOG2;

    type weights_t is array (0 to CURVE_STEPS - 1, 0 to 3) of integer;
    function make_weights return weights_t is
        variable wt : weights_t;
    begin
        for t in 0 to STEPS - 1 loop
            wt(t, 0) :=    -t*t*t + 2*t*t*STEPS -   t*STEPS*STEPS;
            wt(t, 1) :=  3*t*t*t - 5*t*t*STEPS + 2*STEPS*STEPS*STEPS;
            wt(t, 2) := -3*t*t*t + 4*t*t*STEPS +   t*STEPS*STEPS;
            wt(t, 3) :=     t*t*t -   t*t*STEPS;
        end loop;
        return wt;
    end function;
    constant W : weights_t := make_weights;

    -- v mod n for v in -1 .. n+1 (no divider)
    function wrap(v, n : integer) return integer is
        variable t : integer := v;
    begin
        if t < 0 then t := t + n; end if;
        if t >= n then t := t - n; end if;
        if t >= n then t := t - n; end if;
        return t;
    end function;

    type state_t is (S_IDLE, S_RD_ADDR, S_RD_WAIT, S_CALC, S_FINISH);
    signal state, state_c : state_t;

    type coord4_t is array (0 to 3) of integer range 0 to 1023;
    signal px, px_c, py, py_c : coord4_t;                    -- 4 neighbours
    signal n, n_c             : integer range 0 to MAX_POINTS;
    signal i, i_c             : integer range 0 to MAX_POINTS - 1;
    signal k, k_c             : integer range 0 to 3;
    signal step, step_c       : integer range 0 to CURVE_STEPS - 1;
    signal last_s, last_s_c   : integer range 0 to CURVE_STEPS - 1;
    signal olc, olc_c         : unsigned(OUTLINE_AW downto 0);
    -- registered outputs
    signal ol_we_r, ol_we_c     : std_logic;
    signal ol_addr_r, ol_addr_c : unsigned(OUTLINE_AW - 1 downto 0);
    signal ol_data_r, ol_data_c : std_logic_vector(OUTLINE_DW - 1 downto 0);
    signal done_r, done_c       : std_logic;
begin

    -- Neighbour k of point i: i-1, i, i+1, i+2 (wrapping). Combinational,
    -- so the RAM sees it in S_RD_ADDR and the data is back in S_RD_WAIT.
    pt_addr <= to_unsigned(wrap(i + k - 1, n), POINT_AW) when n > 0
               else (others => '0');

    clocked_process : process (clock, reset)
    begin
        if (reset = '1') then
            state     <= S_IDLE;
            px        <= (others => 0);
            py        <= (others => 0);
            n         <= 0;
            i         <= 0;
            k         <= 0;
            step      <= 0;
            last_s    <= 0;
            olc       <= (others => '0');
            ol_we_r   <= '0';
            ol_addr_r <= (others => '0');
            ol_data_r <= (others => '0');
            done_r    <= '0';
        elsif (rising_edge(clock)) then
            state     <= state_c;
            px        <= px_c;
            py        <= py_c;
            n         <= n_c;
            i         <= i_c;
            k         <= k_c;
            step      <= step_c;
            last_s    <= last_s_c;
            olc       <= olc_c;
            ol_we_r   <= ol_we_c;
            ol_addr_r <= ol_addr_c;
            ol_data_r <= ol_data_c;
            done_r    <= done_c;
        end if;
    end process clocked_process;

    fsm_process : process (start, count, pt_data, i, k, last_s, n, ol_addr_r,
                           ol_data_r, olc, px, py, state, step)
        variable sx, sy : signed(31 downto 0);
    begin
        -- defaults: hold every register, no pulses
        state_c   <= state;
        px_c      <= px;
        py_c      <= py;
        n_c       <= n;
        i_c       <= i;
        k_c       <= k;
        step_c    <= step;
        last_s_c  <= last_s;
        olc_c     <= olc;
        ol_we_c   <= '0';
        ol_addr_c <= ol_addr_r;
        ol_data_c <= ol_data_r;
        done_c    <= '0';

        case state is
            when S_IDLE =>
                if (start = '1') then
                    n_c   <= to_integer(count);
                    i_c   <= 0;
                    k_c   <= 0;
                    olc_c <= (others => '0');
                    if (count < 3) then last_s_c <= 0; else last_s_c <= STEPS - 1; end if;
                    if (count = 0) then state_c <= S_FINISH; else state_c <= S_RD_ADDR; end if;
                end if;

            when S_RD_ADDR =>
                state_c <= S_RD_WAIT;

            when S_RD_WAIT =>
                px_c(k) <= to_integer(unsigned(pt_data(19 downto 10)));
                py_c(k) <= to_integer(unsigned(pt_data(9 downto 0)));
                if (k = 3) then
                    step_c  <= 0;
                    state_c <= S_CALC;
                else
                    k_c     <= k + 1;
                    state_c <= S_RD_ADDR;
                end if;

            when S_CALC =>
                sx := to_signed(W(step,0)*px(0) + W(step,1)*px(1) + W(step,2)*px(2) + W(step,3)*px(3), 32);
                sy := to_signed(W(step,0)*py(0) + W(step,1)*py(1) + W(step,2)*py(2) + W(step,3)*py(3), 32);
                sx := shift_right(sx, SHIFT);                  -- floor, like C >>
                sy := shift_right(sy, SHIFT);
                ol_we_c   <= '1';
                ol_addr_c <= olc(OUTLINE_AW - 1 downto 0);
                ol_data_c <= std_logic_vector(sx(11 downto 0)) & std_logic_vector(sy(11 downto 0));
                olc_c     <= olc + 1;
                if (step = last_s) then
                    if (i = n - 1) then
                        state_c <= S_FINISH;
                    else
                        i_c     <= i + 1;
                        k_c     <= 0;
                        state_c <= S_RD_ADDR;
                    end if;
                else
                    step_c <= step + 1;
                end if;

            when S_FINISH =>
                done_c  <= '1';
                state_c <= S_IDLE;

            when OTHERS =>
                state_c <= S_IDLE;
        end case;
    end process fsm_process;

    ol_we    <= ol_we_r;
    ol_addr  <= ol_addr_r;
    ol_data  <= ol_data_r;
    done     <= done_r;
    ol_count <= olc;

end architecture rtl;
