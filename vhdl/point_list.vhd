library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

--------------------------------------------------------------------------
-- Point list ("store vertices" box of the system diagram).
--
--   cursor_control --place, cursor_x/y--> point_list --pt_*, build--> render3d
--   done_n (button) ----------------------^
--
-- Each `place` pulse stores the cursor position as the next point, up to
-- MAX_POINTS (more are ignored). Pressing done (active low, synchronised
-- and debounced here like cursor_control's keys) asks render3d to build
-- the 3D shape, if there are at least 3 points. After a build the list
-- is marked `fresh`: the next placed point starts a new list (address 0,
-- count 1), so each shape is drawn from its own points. The count is not
-- cleared at the build itself because shape_builder reads pt_count when
-- the build actually starts (it may wait for the current frame setup);
-- the next place is at least one debounce (~10 ms) later. Pressing done
-- again before placing anything rebuilds the same shape. Reset also
-- clears the list.
--
-- pt_we / pt_addr / pt_x / pt_y write the point into render3d's point
-- RAM; pt_count is how many points are stored (render3d draws them and
-- builds from the first pt_count).
--
-- FSM (two-process, like the earlier labs): only one state matters, so
-- the "FSM" is the count plus two 1-clock pulses (pt_we, build).
--------------------------------------------------------------------------
entity point_list is
    generic (
        MAX_POINTS     : natural := 32;
        DEBOUNCE_TICKS : natural := 2**20
    );
    port (
        clock    : in  std_logic;
        reset    : in  std_logic;                       -- active high
        -- from cursor_control
        place    : in  std_logic;                       -- 1-clock pulse
        cursor_x : in  unsigned(9 downto 0);
        cursor_y : in  unsigned(9 downto 0);
        -- done button, active low (raw: synchronised and debounced here)
        done_n   : in  std_logic;
        -- to render3d
        pt_we    : out std_logic;
        pt_addr  : out unsigned(4 downto 0);
        pt_x     : out unsigned(9 downto 0);
        pt_y     : out unsigned(9 downto 0);
        pt_count : out unsigned(5 downto 0);
        build    : out std_logic                        -- 1-clock pulse
    );
end entity point_list;


architecture rtl of point_list is

    ----------------------------------------------------------------------
    -- Signal Declarations
    ----------------------------------------------------------------------
    -- done button: 2-flop synchroniser, then a debounced level
    signal done_meta, done_sync : std_logic;
    signal done_stable, done_stable_c : std_logic;      -- debounced, active low
    signal done_prev   : std_logic;
    signal done_cnt, done_cnt_c : natural range 0 to DEBOUNCE_TICKS;
    signal done_click  : std_logic;                     -- 1 clock per press

    signal count, count_c       : unsigned(5 downto 0);
    signal pt_we_r, pt_we_c     : std_logic;
    signal pt_addr_r, pt_addr_c : unsigned(4 downto 0);
    signal pt_x_r, pt_x_c       : unsigned(9 downto 0);
    signal pt_y_r, pt_y_c       : unsigned(9 downto 0);
    signal build_r, build_c     : std_logic;
    signal fresh, fresh_c       : std_logic;            -- next place starts a new list

begin

    clocked_process : process (clock, reset)
    begin
        if (reset = '1') then
            done_meta   <= '1';                         -- not pressed
            done_sync   <= '1';
            done_stable <= '1';
            done_prev   <= '1';
            done_cnt    <= 0;
            count       <= (others => '0');
            pt_we_r     <= '0';
            pt_addr_r   <= (others => '0');
            pt_x_r      <= (others => '0');
            pt_y_r      <= (others => '0');
            build_r     <= '0';
            fresh       <= '0';
        elsif (rising_edge(clock)) then
            done_meta   <= done_n;
            done_sync   <= done_meta;
            done_stable <= done_stable_c;
            done_prev   <= done_stable;
            done_cnt    <= done_cnt_c;
            count       <= count_c;
            pt_we_r     <= pt_we_c;
            pt_addr_r   <= pt_addr_c;
            pt_x_r      <= pt_x_c;
            pt_y_r      <= pt_y_c;
            build_r     <= build_c;
            fresh       <= fresh_c;
        end if;
    end process clocked_process;

    -- press = debounced level falls (1 -> 0)
    done_click <= done_prev and not done_stable;

    fsm_process : process (place, cursor_x, cursor_y, done_sync, done_stable,
                           done_cnt, done_click, count, pt_addr_r, pt_x_r,
                           pt_y_r, fresh)
    begin
        -- defaults: hold every register, no pulses
        done_stable_c <= done_stable;
        done_cnt_c    <= done_cnt;
        count_c       <= count;
        pt_we_c       <= '0';
        pt_addr_c     <= pt_addr_r;
        pt_x_c        <= pt_x_r;
        pt_y_c        <= pt_y_r;
        build_c       <= '0';
        fresh_c       <= fresh;

        -- Debounce: the input must differ from the stable level for
        -- DEBOUNCE_TICKS clocks in a row before the level changes.
        if (done_sync = done_stable) then
            done_cnt_c <= 0;
        elsif (done_cnt = DEBOUNCE_TICKS) then
            done_stable_c <= done_sync;
            done_cnt_c    <= 0;
        else
            done_cnt_c <= done_cnt + 1;
        end if;

        -- Store the cursor as the next point (the first of a new list if
        -- the last list has been built)
        if (place = '1' and fresh = '1') then
            pt_we_c   <= '1';
            pt_addr_c <= (others => '0');
            pt_x_c    <= cursor_x;
            pt_y_c    <= cursor_y;
            count_c   <= to_unsigned(1, count'length);
            fresh_c   <= '0';
        elsif (place = '1' and count < MAX_POINTS) then
            pt_we_c   <= '1';
            pt_addr_c <= count(4 downto 0);
            pt_x_c    <= cursor_x;
            pt_y_c    <= cursor_y;
            count_c   <= count + 1;
        end if;

        -- Build (needs 3 points for a closed outline)
        if (done_click = '1' and count >= 3) then
            build_c <= '1';
            fresh_c <= '1';
        end if;
    end process fsm_process;

    pt_we    <= pt_we_r;
    pt_addr  <= pt_addr_r;
    pt_x     <= pt_x_r;
    pt_y     <= pt_y_r;
    pt_count <= count;
    build    <= build_r;

end architecture rtl;
