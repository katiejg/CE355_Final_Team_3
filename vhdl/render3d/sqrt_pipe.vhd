library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- sqrt_pipe -- integer square root, floor(sqrt(radicand)) (decisions Q9, Q23).
--
-- Plain VHDL (no vendor IP), so the same code is simulated and
-- synthesized. 40-bit radicand, 20-bit root, same result as the C model's
-- isqrt64. Only used while a shape is built (inflate heights, normals),
-- and both users issue one input and wait for out_valid before the next,
-- so it works on one input at a time: 20 clocks, one root bit per clock,
-- no multiplier.
--
-- Digit-by-digit method, per step i = 19 .. 0:
--     rem   = (rem << 2) | next 2 bits of the radicand
--     trial = (root << 2) | 1
--     if rem >= trial: rem -= trial, root = (root << 1) | 1
--     else:            root = root << 1
--
-- FSM (two-process):  S_IDLE --in_valid--> S_RUN (20 clocks) -> S_IDLE,
-- pulsing out_valid with the root. An input that arrives while busy is
-- ignored (never happens; flagged in simulation).
--------------------------------------------------------------------------
entity sqrt_pipe is
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;
        in_valid  : in  std_logic;
        radicand  : in  unsigned(SQRT_IN_W - 1 downto 0);
        out_valid : out std_logic;
        root      : out unsigned(SQRT_OUT_W - 1 downto 0)
    );
end entity sqrt_pipe;

architecture rtl of sqrt_pipe is
    type state_t is (S_IDLE, S_RUN);
    signal state, state_c : state_t;
    signal x, x_c         : unsigned(SQRT_IN_W - 1 downto 0);   -- radicand, shifted left 2 per step
    signal rem_r, rem_c   : unsigned(SQRT_OUT_W + 1 downto 0);  -- 22 bits
    signal root_r, root_c : unsigned(SQRT_OUT_W - 1 downto 0);
    signal step, step_c   : integer range 0 to SQRT_OUT_W - 1;
    signal done_r, done_c : std_logic;
begin

    clocked_process : process (clock, reset)
    begin
        if (reset = '1') then
            state  <= S_IDLE;
            x      <= (others => '0');
            rem_r  <= (others => '0');
            root_r <= (others => '0');
            step   <= 0;
            done_r <= '0';
        elsif (rising_edge(clock)) then
            state  <= state_c;
            x      <= x_c;
            rem_r  <= rem_c;
            root_r <= root_c;
            step   <= step_c;
            done_r <= done_c;
        end if;
    end process clocked_process;

    fsm_process : process (in_valid, radicand, state, x, rem_r, root_r, step)
        variable rm    : unsigned(SQRT_OUT_W + 1 downto 0);
        variable trial : unsigned(SQRT_OUT_W + 1 downto 0);
    begin
        -- defaults: hold every register, no pulse
        state_c <= state;
        x_c     <= x;
        rem_c   <= rem_r;
        root_c  <= root_r;
        step_c  <= step;
        done_c  <= '0';

        case state is
            when S_IDLE =>
                if (in_valid = '1') then
                    x_c     <= radicand;
                    rem_c   <= (others => '0');
                    root_c  <= (others => '0');
                    step_c  <= SQRT_OUT_W - 1;
                    state_c <= S_RUN;
                end if;

            when S_RUN =>
                -- bring down the top 2 bits of what is left of the radicand
                rm    := rem_r(SQRT_OUT_W - 1 downto 0) & x(SQRT_IN_W - 1 downto SQRT_IN_W - 2);
                trial := root_r & "01";                     -- (root << 2) | 1
                if (rm >= trial) then
                    rem_c  <= rm - trial;
                    root_c <= root_r(SQRT_OUT_W - 2 downto 0) & '1';
                else
                    rem_c  <= rm;
                    root_c <= root_r(SQRT_OUT_W - 2 downto 0) & '0';
                end if;
                x_c <= shift_left(x, 2);
                if (step = 0) then
                    done_c  <= '1';
                    state_c <= S_IDLE;
                else
                    step_c <= step - 1;
                end if;

            when OTHERS =>
                state_c <= S_IDLE;
        end case;
    end process fsm_process;

    out_valid <= done_r;
    root      <= root_r;

    -- synthesis translate_off
    assert not (rising_edge(clock) and in_valid = '1' and state = S_RUN)
        report "sqrt_pipe: new input while busy (ignored)" severity warning;
    -- synthesis translate_on

end architecture rtl;
