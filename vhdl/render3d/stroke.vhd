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
-- FSM:  IDLE -> RD_ADDR <-> RD_WAIT (4 neighbours) -> CALC (CURVE_STEPS outline
--       points) -> back to RD_ADDR for the next point, or FINISH.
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

    type state_t is (IDLE, RD_ADDR, RD_WAIT, CALC, FINISH);
    signal state : state_t;

    type coord4_t is array (0 to 3) of integer range 0 to 1023;
    signal px, py    : coord4_t;
    signal n         : integer range 0 to MAX_POINTS;
    signal i         : integer range 0 to MAX_POINTS - 1;
    signal k         : integer range 0 to 3;
    signal step      : integer range 0 to CURVE_STEPS - 1;
    signal last_s    : integer range 0 to CURVE_STEPS - 1;
    signal olc       : unsigned(OUTLINE_AW downto 0);
begin

    -- Neighbour k of point i: i-1, i, i+1, i+2 (wrapping). Combinational,
    -- so the RAM sees it in RD_ADDR and the data is back in RD_WAIT.
    pt_addr <= to_unsigned(wrap(i + k - 1, n), POINT_AW) when n > 0
               else (others => '0');

    process (clock)
        variable sx, sy : signed(31 downto 0);
    begin
        if rising_edge(clock) then
            ol_we <= '0';
            done  <= '0';
            if reset = '1' then
                state <= IDLE;
                olc   <= (others => '0');
            else
                case state is
                    when IDLE =>
                        if start = '1' then
                            n   <= to_integer(count);
                            i   <= 0;
                            k   <= 0;
                            olc <= (others => '0');
                            if count < 3 then last_s <= 0; else last_s <= STEPS - 1; end if;
                            if count = 0 then state <= FINISH; else state <= RD_ADDR; end if;
                        end if;

                    when RD_ADDR =>
                        state <= RD_WAIT;

                    when RD_WAIT =>
                        px(k) <= to_integer(unsigned(pt_data(19 downto 10)));
                        py(k) <= to_integer(unsigned(pt_data(9 downto 0)));
                        if k = 3 then
                            step  <= 0;
                            state <= CALC;
                        else
                            k     <= k + 1;
                            state <= RD_ADDR;
                        end if;

                    when CALC =>
                        sx := to_signed(W(step,0)*px(0) + W(step,1)*px(1) + W(step,2)*px(2) + W(step,3)*px(3), 32);
                        sy := to_signed(W(step,0)*py(0) + W(step,1)*py(1) + W(step,2)*py(2) + W(step,3)*py(3), 32);
                        sx := shift_right(sx, SHIFT);                  -- floor, like C >>
                        sy := shift_right(sy, SHIFT);
                        ol_we   <= '1';
                        ol_addr <= olc(OUTLINE_AW - 1 downto 0);
                        ol_data <= std_logic_vector(sx(11 downto 0)) & std_logic_vector(sy(11 downto 0));
                        olc     <= olc + 1;
                        if step = last_s then
                            if i = n - 1 then
                                state <= FINISH;
                            else
                                i     <= i + 1;
                                k     <= 0;
                                state <= RD_ADDR;
                            end if;
                        else
                            step <= step + 1;
                        end if;

                    when FINISH =>
                        done  <= '1';
                        state <= IDLE;
                end case;
            end if;
        end if;
    end process;

    ol_count <= olc;

end architecture rtl;
