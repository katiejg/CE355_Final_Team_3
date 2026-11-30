library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- REFERENCES:
-- filters.vhd from Lab 5 (Image Processor) of COMP_ENG 355
-- viewport.vhd from Lab 4 of COMP_ENG 355
--
-- AI Usage Declaration: Claude Sonnet 5.5 (also ChatGPT which was kind of worse...) was used for key press filtering and general debugging.

--------------------------------------------------------------------------
-- Cursor control.
--
-- Includes keys synchronizer, but unsure if that is necessary
-- since it worked fine in Mandelbrot lab...
--
--------------------------------------------------------------------------
entity cursor_control is
    generic (
        IMG_W               : natural := 640;
        IMG_H               : natural := 480;
        --ADDR_W              : natural := 19;
        START_X             : natural := 320;   -- (IMG_W/2)
        START_Y             : natural := 240;   -- (IMG_H/2)
        STEP                : natural := 8;     -- pixels per move
        DEBOUNCE_TICKS      : natural := 2**20;
        HOLD_DELAY_TICKS    : natural := 40_000_000; -- in ms
        REPEAT_TICKS        : natural := 4_000_000  -- in ms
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
        --     active low: left, right, up, down.
        --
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

    --------------------------------------------------------------------
    -- Signals
    --------------------------------------------------------------------
    ---- Cursor position
    signal x_pos    : natural range 0 to (IMG_W - 1);
    signal y_pos    : natural range 0 to (IMG_H - 1);

    ---- Keys
    ------ Debouncer
    type cnt_array_t is array (0 to 4) of natural range 0 to DEBOUNCE_TICKS; -- one per key
    signal key_cnt      : cnt_array_t;
    signal keys_stable  : std_logic_vector(4 downto 0);
    signal keys_prev    : std_logic_vector(4 downto 0);
    signal keys_click   : std_logic_vector(4 downto 0);
    ------ Synchronizer
    signal keys_meta : std_logic_vector(4 downto 0);
    signal keys_sync : std_logic_vector(4 downto 0);

    ---- FSM
    type state_t is (
        IDLE,
        MOVE,
        WAIT_HELD
    );

    signal cursor_state : state_t;
    signal dir          : natural range 0 to 3;
    signal repeating    : boolean;
    signal hold_cnt     : natural range 0 to HOLD_DELAY_TICKS;
    signal repeat_cnt   : natural range 0 to REPEAT_TICKS;

    ---- Button aliases
    alias key_place : std_logic is keys_n(4);
    alias key_left  : std_logic is keys_n(3);
    alias key_right : std_logic is keys_n(2);
    alias key_up    : std_logic is keys_n(1);
    alias key_down  : std_logic is keys_n(0);

begin
    cursor_x    <= to_unsigned(x_pos, 10);
    cursor_y    <= to_unsigned(y_pos, 10);

    key_sync_process : process (clock, reset) is
    begin
        if ( reset = '1' ) then
            keys_meta <= (others => '1');   -- no keys pressed
            keys_sync <= (others => '1');
        elsif rising_edge(clock) then
            keys_meta <= keys_n;
            keys_sync <= keys_meta;
        end if;
    end process key_sync_process;

    ----------------------------------------------------------------------
    -- Debounce button
    ----------------------------------------------------------------------
    debounce_process : process (clock, reset) is
    begin
        if (reset = '1') then
            keys_stable <= (others => '1');
            keys_prev   <= (others => '1');
            key_cnt     <= (others => 0);
        elsif rising_edge(clock) then
            keys_prev <= keys_stable;
            for i in 0 to 4 loop
                if (keys_sync(i) = keys_stable(i)) then
                    key_cnt(i) <= 0;
                elsif (key_cnt(i) = DEBOUNCE_TICKS) then
                    keys_stable(i)  <= keys_sync(i);
                    key_cnt(i)      <= 0;
                else
                    key_cnt(i)      <= key_cnt(i) + 1;
                end if;
            end loop;
        end if;
    end process debounce_process;

    -- Button press detection (after debounce)
    keys_click <= keys_prev and not keys_stable;
    place <= keys_click(K_PLACE);

    ----------------------------------------------------------------------
    -- Cursor Control FSM.
    -- IDLE: waiting for button press
    -- MOVE: move cursor by STEP pixels
    -- WAIT_HELD: wait for release or hold/repeat timer
    --
    -- First repeat occurs after HOLD_DELAY_TICKS
    -- Repeats after occur after REPEAT_TICKS
    ----------------------------------------------------------------------
    cursor_fsm : process (reset, clock) is
        variable limit : natural; -- TODO: check, should this be a variable...?
    begin
        if ( reset = '1' ) then
            cursor_state    <= IDLE;
            x_pos           <= START_X;
            y_pos           <= START_Y;
            dir             <= K_UP;
            repeating       <= false;
            hold_cnt        <= 0;
            repeat_cnt      <= 0;
        elsif rising_edge(clock) then
            case cursor_state is
                when IDLE =>
                    repeating <= false;
                    hold_cnt <= 0;
                    repeat_cnt <= 0;
                    if (keys_click(K_PLACE) = '1') then
                        -- Place a vertex
                    elsif (keys_click(3 downto 0) /= "0000") then
                        -- Priority encoder, vertical movement first
                        if (keys_click(K_UP) = '1') then
                            dir <= K_UP;
                        elsif (keys_click(K_DOWN) = '1') then
                            dir <= K_DOWN;
                        elsif (keys_click(K_LEFT) = '1') then
                            dir <= K_LEFT;
                        else
                            dir <= K_RIGHT;
                        end if;
                        cursor_state <= MOVE;
                    end if;
                when MOVE =>
                    case dir is
                        -- Recall, (0,0) is top-left of frame
                        when K_UP =>
                            if (y_pos < STEP) then -- if close to a boundary
                                y_pos <= 0;
                            else
                                y_pos <= y_pos - STEP;
                            end if;
                        when K_DOWN =>
                            if (y_pos + STEP > IMG_H-1) then
                                y_pos <= IMG_H - 1; -- Saturate
                            else
                                y_pos <= y_pos + STEP;
                            end if;
                        when K_LEFT =>
                            if (x_pos < STEP) then
                                x_pos <= 0;
                            else
                                x_pos <= x_pos - STEP;
                            end if;
                        when others => -- K_RIGHT
                            if (x_pos + STEP > IMG_W-1) then
                                x_pos <= IMG_W-1;
                            else
                                x_pos <= x_pos + STEP;
                            end if;
                    end case;
                    hold_cnt <= 0;
                    repeat_cnt <= 0;
                    cursor_state <= WAIT_HELD;

                when WAIT_HELD =>
                    if (repeating = false) then
                        limit := HOLD_DELAY_TICKS;
                    else
                        limit := REPEAT_TICKS;
                    end if;
                    if (keys_stable(dir) = '1') then
                        -- key released
                        cursor_state <= IDLE;
                        hold_cnt <= 0;
                        repeat_cnt <= 0;
                    elsif (repeating = false) then
                        if (hold_cnt >= HOLD_DELAY_TICKS) then
                            repeating <= true;
                            cursor_state <= MOVE;
                            hold_cnt <= 0;
                        else
                            hold_cnt <= hold_cnt + 1;
                        end if;
                    else
                        if (repeat_cnt >= REPEAT_TICKS) then
                            cursor_state <= MOVE;
                            repeat_cnt <= 0;
                        else
                            repeat_cnt <= repeat_cnt + 1;
                        end if;
                    end if;
            end case;
        end if;
    end process cursor_fsm;

end architecture rtl;
