library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- render_ctrl -- sequences the 3D design.  C reference: main.c's loop.
--
-- FSM:
--   EMPTY  -- no shape. Object hidden.            build -> BUILD
--   BUILD  -- shape_builder running (it uses the divider). -> WAIT_VB
--   WAIT_VB-- waiting for vertical blanking (frame_sync rising edge)
--             -> SETUP; a pending build -> BUILD
--   SETUP  -- frame_setup running with this frame's angle (it uses the
--             divider). Must finish inside vertical blanking.  -> LINE0
--   LINE0  -- start line_renderer on line 0 (later lines are started by
--             the compositor as the display reaches them). Object shown.
--             Advance the angle every FRAMES_PER_STEP frames. -> WAIT_VB
--
-- The angle restarts at 0 on every build, so the first frame after a build
-- matches the C model's frame 0 (and frame k * FRAMES_PER_STEP its frame k).
--------------------------------------------------------------------------
entity render_ctrl is
    generic (
        FRAMES_PER_STEP : positive := 4                 -- 4: one turn in ~2 s
    );
    port (
        clock      : in  std_logic;
        reset      : in  std_logic;
        build      : in  std_logic;
        frame_sync : in  std_logic;
        sb_start   : out std_logic;                     -- shape_builder
        sb_done    : in  std_logic;
        fs_start   : out std_logic;                     -- frame_setup
        fs_done    : in  std_logic;
        line0      : out std_logic;                     -- line_renderer, line 0
        ry         : out unsigned(ANGLE_W - 1 downto 0);
        obj_en     : out std_logic;
        div_shape  : out std_logic                      -- '1': divider to shape_builder
    );
end entity render_ctrl;

architecture rtl of render_ctrl is
    type state_t is (EMPTY, BUILD_S, WAIT_VB, SETUP, LINE0_S);
    signal state   : state_t;
    signal fs_d    : std_logic;
    signal pending : std_logic;                         -- build requested while busy
    signal angle   : unsigned(ANGLE_W - 1 downto 0);
    signal fcount  : integer range 0 to FRAMES_PER_STEP - 1;
    signal shown   : std_logic;
begin

    process (clock)
    begin
        if rising_edge(clock) then
            sb_start <= '0';
            fs_start <= '0';
            line0    <= '0';
            fs_d     <= frame_sync;
            if reset = '1' then
                state   <= EMPTY;
                pending <= '0';
                shown   <= '0';
                angle   <= (others => '0');
                fcount  <= 0;
            else
                if build = '1' and state /= EMPTY and state /= WAIT_VB then
                    pending <= '1';
                end if;
                case state is
                    when EMPTY =>
                        if build = '1' then sb_start <= '1'; state <= BUILD_S; end if;

                    when BUILD_S =>
                        shown <= '0';
                        if sb_done = '1' then
                            angle  <= (others => '0');
                            fcount <= 0;
                            state  <= WAIT_VB;
                        end if;

                    when WAIT_VB =>
                        if build = '1' or pending = '1' then
                            pending  <= '0';
                            sb_start <= '1';
                            state    <= BUILD_S;
                        elsif frame_sync = '1' and fs_d = '0' then
                            fs_start <= '1';
                            state    <= SETUP;
                        end if;

                    when SETUP =>
                        if fs_done = '1' then state <= LINE0_S; end if;

                    when LINE0_S =>
                        line0 <= '1';
                        shown <= '1';
                        if fcount = FRAMES_PER_STEP - 1 then
                            fcount <= 0;
                            angle  <= angle + SPIN_STEP;
                        else
                            fcount <= fcount + 1;
                        end if;
                        state <= WAIT_VB;
                end case;
            end if;
        end if;
    end process;

    ry        <= angle;
    obj_en    <= shown;
    div_shape <= '1' when state = BUILD_S else '0';

end architecture rtl;
