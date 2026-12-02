library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

--------------------------------------------------------------------------
-- tb_cursor_control -- self-checking test of cursor_control.vhd.
--
-- There is no C model for the cursor, so this testbench knows the right
-- answers itself and ends with "tb_cursor_control: PASS" or
-- "tb_cursor_control: FAIL, N errors". Times are shortened (debounce 4,
-- hold 200, repeat 50 clocks) so it runs in about a second; the logic is
-- the same as on the board (debounce 2^20, hold 0.4 s, repeat 40 ms).
--
-- Tests, with the board input each one stands for:
--   1. reset:      cursor at the start position, no place pulse
--   2. buttons:    one short press of each direction moves exactly STEP
--   3. bounce:     a glitch shorter than the debounce time does nothing
--   4. hold:       holding a button moves once, waits HOLD_DELAY, then
--                  repeats every ~REPEAT; nothing more after release
--   5. two keys:   a second direction pressed while one is held is ignored
--   6. edges:      the cursor stops at 0 and at 639 / 479 on all four sides
--   7. place, as a button (KEY-style short press): exactly one pulse
--   8. place, as a switch (SW0 held down for a long time): exactly one
--      pulse, on the flip down; none on the flip back up; cursor not moved
--   9. switch left down through reset: NO place pulse after reset (a
--      switch already down is not a press); flipping it up and down
--      again then places exactly one point
--
-- DATA / OUT_DIR are unused; they exist because render3d.do passes them
-- to every testbench.
--------------------------------------------------------------------------
entity tb_cursor_control is
    generic (
        DATA    : string := "";
        OUT_DIR : string := ""
    );
end entity tb_cursor_control;

architecture sim of tb_cursor_control is
    constant DEBOUNCE : natural := 4;
    constant HOLD     : natural := 200;
    constant REPEAT   : natural := 50;
    constant STEP     : natural := 8;
    constant START_X  : natural := 320;
    constant START_Y  : natural := 240;
    constant TAP      : natural := 4 * DEBOUNCE + 10;   -- a short press (well under HOLD)

    constant K_DOWN  : natural := 0;
    constant K_UP    : natural := 1;
    constant K_RIGHT : natural := 2;
    constant K_LEFT  : natural := 3;
    constant K_PLACE : natural := 4;

    signal clock    : std_logic := '0';
    signal reset    : std_logic := '1';
    signal keys_n   : std_logic_vector(4 downto 0) := (others => '1');
    signal cursor_x : unsigned(9 downto 0);
    signal cursor_y : unsigned(9 downto 0);
    signal place    : std_logic;

    -- counted by the monitor process
    signal moves, places : natural := 0;
begin
    clock <= not clock after 5 ns;

    dut : entity work.cursor_control
        generic map (IMG_W => 640, IMG_H => 480, START_X => START_X, START_Y => START_Y,
                     STEP => STEP, DEBOUNCE_TICKS => DEBOUNCE,
                     HOLD_DELAY_TICKS => HOLD, REPEAT_TICKS => REPEAT)
        port map (clock, reset, keys_n, cursor_x, cursor_y, place);

    -- Count every cursor move and every place pulse
    monitor : process (clock)
        variable last_x, last_y : unsigned(9 downto 0) := (others => '0');
    begin
        if rising_edge(clock) then
            if reset = '0' and (cursor_x /= last_x or cursor_y /= last_y) then
                moves <= moves + 1;
            end if;
            if place = '1' then
                places <= places + 1;
            end if;
            last_x := cursor_x;
            last_y := cursor_y;
        end if;
    end process;

    test : process
        variable errors : natural := 0;
        variable m0, p0 : natural;

        procedure tick(n : natural) is
        begin
            for i in 1 to n loop wait until rising_edge(clock); end loop;
        end procedure;

        procedure check(cond : boolean; msg : string) is
        begin
            if cond then
                report "  ok: " & msg;
            else
                errors := errors + 1;
                report "  FAIL: " & msg severity error;
            end if;
        end procedure;

        procedure expect_xy(x, y : natural; msg : string) is
        begin
            check(cursor_x = x and cursor_y = y,
                  msg & " -- cursor (" & integer'image(to_integer(cursor_x)) & ", "
                  & integer'image(to_integer(cursor_y)) & "), expected ("
                  & integer'image(x) & ", " & integer'image(y) & ")");
        end procedure;

        -- press key k for `len` clocks, then release for TAP clocks
        procedure press(k : natural; len : natural := TAP) is
        begin
            keys_n(k) <= '0';
            tick(len);
            keys_n(k) <= '1';
            tick(TAP);
        end procedure;

        -- n short presses of key k
        procedure presses(k, n : natural) is
        begin
            for i in 1 to n loop press(k); end loop;
        end procedure;
    begin
        tick(3);
        reset <= '0';
        tick(TAP);

        report "1. reset";
        expect_xy(START_X, START_Y, "starts at the start position");
        check(places = 0, "no place pulse after reset");

        report "2. one short press per direction";
        press(K_RIGHT);  expect_xy(START_X + STEP, START_Y, "right moves +8 in x");
        press(K_LEFT);   expect_xy(START_X, START_Y, "left moves -8 in x");
        press(K_DOWN);   expect_xy(START_X, START_Y + STEP, "down moves +8 in y");
        press(K_UP);     expect_xy(START_X, START_Y, "up moves -8 in y");

        report "3. bounce shorter than the debounce time";
        m0 := moves;
        keys_n(K_RIGHT) <= '0';  tick(DEBOUNCE - 2);  keys_n(K_RIGHT) <= '1';
        tick(TAP);
        check(moves = m0, "a " & integer'image(DEBOUNCE - 2) & "-clock glitch does not move the cursor");

        report "4. hold to repeat";
        m0 := moves;
        keys_n(K_RIGHT) <= '0';
        tick(HOLD / 2);
        check(moves - m0 = 1, "moves once at once, then waits (no repeat before the hold delay)");
        -- the first repeat comes ~HOLD + 2 clocks after the first move, then
        -- one every REPEAT + 2 clocks; hold long enough for 4 repeats
        tick(HOLD / 2 + 2 + 4 * (REPEAT + 2) - REPEAT / 2);
        check(moves - m0 = 5, "held: 1 move + 4 repeats, got "
              & integer'image(moves - m0) & " moves");
        keys_n(K_RIGHT) <= '1';
        tick(TAP);
        m0 := moves;
        tick(2 * REPEAT);
        check(moves = m0, "no more moves after release");
        presses(K_LEFT, 5);
        expect_xy(START_X, START_Y, "back to the start");

        report "5. second direction while one is held";
        keys_n(K_RIGHT) <= '0';  tick(TAP);                     -- held, below the hold delay
        press(K_DOWN);                                          -- ignored
        keys_n(K_RIGHT) <= '1';  tick(TAP);
        expect_xy(START_X + STEP, START_Y, "only the held direction moved");
        press(K_LEFT);

        report "6. screen edges";
        presses(K_LEFT, START_X / STEP + 5);
        expect_xy(0, START_Y, "left edge stops at x = 0");
        presses(K_UP, START_Y / STEP + 5);
        expect_xy(0, 0, "top edge stops at y = 0");
        presses(K_RIGHT, 639 / STEP + 5);
        expect_xy(639, 0, "right edge stops at x = 639");
        presses(K_DOWN, 479 / STEP + 5);
        expect_xy(639, 479, "bottom edge stops at y = 479");
        press(K_LEFT);
        expect_xy(631, 479, "moves back from the edge");

        report "7. place as a button (short press)";
        p0 := places;
        press(K_PLACE);
        check(places - p0 = 1, "one press, one place pulse");
        expect_xy(631, 479, "placing does not move the cursor");

        report "8. place as a switch (SW0 down for a long time, then up)";
        p0 := places;  m0 := moves;
        keys_n(K_PLACE) <= '0';
        tick(10 * HOLD);                                        -- left down a long time
        check(places - p0 = 1, "flip down: exactly one place pulse, no repeats");
        keys_n(K_PLACE) <= '1';
        tick(10 * TAP);
        check(places - p0 = 1, "flip up: no place pulse");
        check(moves = m0, "the cursor did not move");

        report "9. switch left down through reset";
        keys_n(K_PLACE) <= '0';
        reset <= '1';  tick(3);
        p0 := places;
        reset <= '0';
        tick(10 * TAP);
        expect_xy(START_X, START_Y, "reset returns the cursor to the start");
        check(places - p0 = 0, "no place pulse after reset with SW0 already down");
        keys_n(K_PLACE) <= '1';
        tick(10 * TAP);
        check(places - p0 = 0, "flip up: no place pulse");
        keys_n(K_PLACE) <= '0';
        tick(10 * TAP);
        check(places - p0 = 1, "flip down again: exactly one place pulse");
        keys_n(K_PLACE) <= '1';
        tick(10 * TAP);

        if errors = 0 then
            report "tb_cursor_control: PASS";
        else
            report "tb_cursor_control: FAIL, " & integer'image(errors) & " errors" severity error;
        end if;
        std.env.stop;
        wait;
    end process;
end architecture sim;
