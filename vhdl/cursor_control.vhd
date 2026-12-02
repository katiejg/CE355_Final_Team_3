library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- REFERENCES:
-- filters.vhd from Lab 5 (Image Processor) of COMP_ENG 355
-- viewport.vhd from Lab 4 of COMP_ENG 355
-- Two-process FSM style from Lab 6 (mat_vec_mult.vhd, image_reader.vhd)
--
-- AI Usage Declaration: Claude Sonnet 5.5 (also ChatGPT which was kind of worse...) was used for key press filtering and general debugging.

--------------------------------------------------------------------------
-- Cursor control.
--
-- Five active-low inputs: four direction buttons and "place". Each input
-- is synchronised (2 flops), then debounced: it must hold a new level for
-- DEBOUNCE_TICKS clocks before the stable level follows. A press (click)
-- is the stable level falling 1 -> 0.
--
--   * direction click: move the cursor STEP pixels, saturating at the
--     screen edges. Holding the button repeats: first after
--     HOLD_DELAY_TICKS, then every REPEAT_TICKS.
--   * place click: 1-clock `place` pulse (point_list stores the cursor).
--     Works the same from a switch: flipping it down is the click.
--
-- Start-up: for the first START_TICKS clocks after reset the stable levels
-- simply copy the inputs and no clicks are reported, so a switch that is
-- already down when reset is released (SW0 resting down) is not taken as
-- a press. Before this, that placed a stray point at the start position.
--
-- FSM (two-process: fsm_process computes every next value *_c,
-- clocked_process registers them):
--   S_IDLE      wait for a direction click (vertical first if several)
--   S_MOVE      move the cursor one STEP
--   S_WAIT_HELD wait for release (-> S_IDLE) or for the hold / repeat
--               timer (-> S_MOVE)
--------------------------------------------------------------------------
entity cursor_control is
    generic (
        IMG_W               : natural := 640;
        IMG_H               : natural := 480;
        START_X             : natural := 320;   -- (IMG_W/2)
        START_Y             : natural := 240;   -- (IMG_H/2)
        STEP                : natural := 8;     -- pixels per move
        DEBOUNCE_TICKS      : natural := 2**20;
        HOLD_DELAY_TICKS    : natural := 40_000_000; -- clock ticks (0.4 s at 100 MHz)
        REPEAT_TICKS        : natural := 4_000_000   -- clock ticks (40 ms at 100 MHz)
    );
    port (
        clock   : in  std_logic;
        reset   : in  std_logic;                      -- active high

        -- ---- buttons ----
        --     keys_n(0)   down
        --     keys_n(1)   up
        --     keys_n(2)   right
        --     keys_n(3)   left
        --     keys_n(4)   place vertex
        --     all active low.
        keys_n  : in  std_logic_vector(4 downto 0);

        -- ---- cursor position ----
        cursor_x    : out unsigned(9 downto 0);
        cursor_y    : out unsigned(9 downto 0);
        place       : out std_logic
    );
end entity cursor_control;

architecture rtl of cursor_control is
    --------------------------------------------------------------------
    -- Constants
    --------------------------------------------------------------------
    constant K_DOWN     : natural := 0;
    constant K_UP       : natural := 1;
    constant K_RIGHT    : natural := 2;
    constant K_LEFT     : natural := 3;
    constant K_PLACE    : natural := 4;
    -- clocks after reset before clicks count (synchroniser + prev settled)
    constant START_TICKS : natural := 7;

    --------------------------------------------------------------------
    -- Signals
    --------------------------------------------------------------------
    ---- Cursor position
    signal x_pos, x_pos_c   : natural range 0 to (IMG_W - 1);
    signal y_pos, y_pos_c   : natural range 0 to (IMG_H - 1);

    ---- Keys
    ------ Synchronizer
    signal keys_meta : std_logic_vector(4 downto 0);
    signal keys_sync : std_logic_vector(4 downto 0);
    ------ Debouncer
    type cnt_array_t is array (0 to 4) of natural range 0 to DEBOUNCE_TICKS; -- one per key
    signal key_cnt, key_cnt_c         : cnt_array_t;
    signal keys_stable, keys_stable_c : std_logic_vector(4 downto 0);
    signal keys_prev    : std_logic_vector(4 downto 0);
    signal keys_click   : std_logic_vector(4 downto 0);
    ------ Start-up (see header)
    signal start_cnt, start_cnt_c : natural range 0 to START_TICKS;

    ---- FSM
    type state_t is (
        S_IDLE,
        S_MOVE,
        S_WAIT_HELD
    );

    signal state, state_c           : state_t;
    signal dir, dir_c               : natural range 0 to 3;
    signal repeating, repeating_c   : boolean;
    signal hold_cnt, hold_cnt_c     : natural range 0 to HOLD_DELAY_TICKS;
    signal repeat_cnt, repeat_cnt_c : natural range 0 to REPEAT_TICKS;

begin
    cursor_x <= to_unsigned(x_pos, 10);
    cursor_y <= to_unsigned(y_pos, 10);

    -- Button press detection (after debounce), none during start-up
    keys_click <= (keys_prev and not keys_stable) when start_cnt = START_TICKS
                  else (others => '0');
    place      <= keys_click(K_PLACE);

    ----------------------------------------------------------------------
    -- Clocked process: resets and registers every signal.
    ----------------------------------------------------------------------
    clocked_process : process (clock, reset) is
    begin
        if (reset = '1') then
            keys_meta   <= (others => '1');   -- no keys pressed
            keys_sync   <= (others => '1');
            keys_stable <= (others => '1');
            keys_prev   <= (others => '1');
            key_cnt     <= (others => 0);
            start_cnt   <= 0;
            state       <= S_IDLE;
            x_pos       <= START_X;
            y_pos       <= START_Y;
            dir         <= K_UP;
            repeating   <= false;
            hold_cnt    <= 0;
            repeat_cnt  <= 0;
        elsif rising_edge(clock) then
            keys_meta   <= keys_n;            -- 2-flop synchronizer
            keys_sync   <= keys_meta;
            keys_stable <= keys_stable_c;
            keys_prev   <= keys_stable;
            key_cnt     <= key_cnt_c;
            start_cnt   <= start_cnt_c;
            state       <= state_c;
            x_pos       <= x_pos_c;
            y_pos       <= y_pos_c;
            dir         <= dir_c;
            repeating   <= repeating_c;
            hold_cnt    <= hold_cnt_c;
            repeat_cnt  <= repeat_cnt_c;
        end if;
    end process clocked_process;

    ----------------------------------------------------------------------
    -- Combinational process: debounce + cursor FSM.
    --
    -- S_IDLE: waiting for button press
    -- S_MOVE: move cursor by STEP pixels
    -- S_WAIT_HELD: wait for release or hold/repeat timer
    --
    -- First repeat occurs after HOLD_DELAY_TICKS
    -- Repeats after occur after REPEAT_TICKS
    ----------------------------------------------------------------------
    fsm_process : process (x_pos, y_pos, keys_sync, key_cnt, keys_stable,
                           keys_click, state, dir, repeating, hold_cnt,
                           repeat_cnt, start_cnt) is
    begin
        -- defaults: hold every register
        keys_stable_c <= keys_stable;
        key_cnt_c     <= key_cnt;
        start_cnt_c   <= start_cnt;
        state_c       <= state;
        x_pos_c       <= x_pos;
        y_pos_c       <= y_pos;
        dir_c         <= dir;
        repeating_c   <= repeating;
        hold_cnt_c    <= hold_cnt;
        repeat_cnt_c  <= repeat_cnt;

        -- Debounce: a key's stable level changes only after the input has
        -- held the new level for DEBOUNCE_TICKS clocks in a row.
        -- During start-up the stable levels just copy the inputs.
        if (start_cnt < START_TICKS) then
            start_cnt_c   <= start_cnt + 1;
            keys_stable_c <= keys_sync;
            key_cnt_c     <= (others => 0);
        else
            for i in 0 to 4 loop
                if (keys_sync(i) = keys_stable(i)) then
                    key_cnt_c(i) <= 0;
                elsif (key_cnt(i) = DEBOUNCE_TICKS) then
                    keys_stable_c(i) <= keys_sync(i);
                    key_cnt_c(i)     <= 0;
                else
                    key_cnt_c(i) <= key_cnt(i) + 1;
                end if;
            end loop;
        end if;

        case state is
            when S_IDLE =>
                repeating_c  <= false;
                hold_cnt_c   <= 0;
                repeat_cnt_c <= 0;
                if (keys_click(K_PLACE) = '1') then
                    -- Place a vertex: the place output pulses (see above)
                    null;
                elsif (keys_click(3 downto 0) /= "0000") then
                    -- Priority encoder, vertical movement first
                    if (keys_click(K_UP) = '1') then
                        dir_c <= K_UP;
                    elsif (keys_click(K_DOWN) = '1') then
                        dir_c <= K_DOWN;
                    elsif (keys_click(K_LEFT) = '1') then
                        dir_c <= K_LEFT;
                    else
                        dir_c <= K_RIGHT;
                    end if;
                    state_c <= S_MOVE;
                end if;

            when S_MOVE =>
                case dir is
                    -- Recall, (0,0) is top-left of frame
                    when K_UP =>
                        if (y_pos < STEP) then              -- if close to a boundary
                            y_pos_c <= 0;
                        else
                            y_pos_c <= y_pos - STEP;
                        end if;
                    when K_DOWN =>
                        if (y_pos + STEP > IMG_H - 1) then
                            y_pos_c <= IMG_H - 1;           -- Saturate
                        else
                            y_pos_c <= y_pos + STEP;
                        end if;
                    when K_LEFT =>
                        if (x_pos < STEP) then
                            x_pos_c <= 0;
                        else
                            x_pos_c <= x_pos - STEP;
                        end if;
                    when others =>                          -- K_RIGHT
                        if (x_pos + STEP > IMG_W - 1) then
                            x_pos_c <= IMG_W - 1;
                        else
                            x_pos_c <= x_pos + STEP;
                        end if;
                end case;
                hold_cnt_c   <= 0;
                repeat_cnt_c <= 0;
                state_c      <= S_WAIT_HELD;

            when S_WAIT_HELD =>
                if (keys_stable(dir) = '1') then
                    -- key released
                    state_c      <= S_IDLE;
                    hold_cnt_c   <= 0;
                    repeat_cnt_c <= 0;
                elsif (repeating = false) then
                    if (hold_cnt >= HOLD_DELAY_TICKS) then
                        repeating_c <= true;
                        state_c     <= S_MOVE;
                        hold_cnt_c  <= 0;
                    else
                        hold_cnt_c <= hold_cnt + 1;
                    end if;
                else
                    if (repeat_cnt >= REPEAT_TICKS) then
                        state_c      <= S_MOVE;
                        repeat_cnt_c <= 0;
                    else
                        repeat_cnt_c <= repeat_cnt + 1;
                    end if;
                end if;

            when OTHERS =>
                state_c <= S_IDLE;
        end case;
    end process fsm_process;

end architecture rtl;
