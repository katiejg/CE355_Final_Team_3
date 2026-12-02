library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- render_ctrl -- sequences the 3D design.  C reference: main.c's loop.
--
-- FSM (two-process: fsm_process computes every next value *_c,
-- clocked_process registers them):
--   S_EMPTY   -- no shape. Object hidden.            build -> S_BUILD
--   S_BUILD   -- shape_builder running (it uses the divider). -> S_WAIT_VB
--   S_WAIT_VB -- waiting for vertical blanking (frame_sync rising edge)
--                -> S_SETUP; a pending build -> S_BUILD
--   S_SETUP   -- frame_setup running with this frame's angle (it uses the
--                divider). Must finish inside vertical blanking. -> S_LINE0
--   S_LINE0   -- start line_renderer on line 0 (later lines are started by
--                the compositor as the display reaches them). Object shown.
--                Advance the angle every FRAMES_PER_STEP frames. -> S_WAIT_VB
--
-- The angle restarts at 0 on every build, so the first frame after a build
-- matches the C model's frame 0 (and frame k * FRAMES_PER_STEP its frame k).
--
-- Movement (switch SW6, move_en): a phase counter steps once per frame
-- (in S_LINE0, so it is constant while frame_setup runs).  It makes a
-- triangle wave tri = 0 .. 63 .. 0 over 128 frames (~2.1 s), centred as
-- t = tri - 32 (-32 .. 31):
--   bob     = t * 5 / 16     -> -10 .. 9 px   (screen y)
--   breathe = t + t / 2      -> -48 .. 46 px  (camera distance, ~+-10%)
-- Both are 0 when move_en = '0'.  Only adders and shifts.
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
        div_shape  : out std_logic;                     -- '1': divider to shape_builder
        -- movement (switch SW6)
        move_en    : in  std_logic := '0';
        bob        : out signed(BOB_W - 1 downto 0);
        breathe    : out signed(BREATHE_W - 1 downto 0)
    );
end entity render_ctrl;

architecture rtl of render_ctrl is

    ----------------------------------------------------------------------
    -- Signal Declarations
    ----------------------------------------------------------------------
    type state_t is (S_EMPTY, S_BUILD, S_WAIT_VB, S_SETUP, S_LINE0);
    signal state, state_c       : state_t;
    signal fs_d                 : std_logic;            -- frame_sync, 1 clock late
    signal pending, pending_c   : std_logic;            -- build requested while busy
    signal angle, angle_c       : unsigned(ANGLE_W - 1 downto 0);
    signal fcount, fcount_c     : integer range 0 to FRAMES_PER_STEP - 1;
    signal shown, shown_c       : std_logic;
    -- registered 1-clock pulses
    signal sb_start_r, sb_start_c : std_logic;
    signal fs_start_r, fs_start_c : std_logic;
    signal line0_r, line0_c       : std_logic;
    -- movement
    signal phase, phase_c         : unsigned(MOVE_PHASE_W - 1 downto 0);
    signal bob_r, bob_c           : signed(BOB_W - 1 downto 0);
    signal breathe_r, breathe_c   : signed(BREATHE_W - 1 downto 0);

begin

    clocked_process : process (clock, reset)
    begin
        if (reset = '1') then
            state      <= S_EMPTY;
            fs_d       <= '0';
            pending    <= '0';
            angle      <= (others => '0');
            fcount     <= 0;
            shown      <= '0';
            sb_start_r <= '0';
            fs_start_r <= '0';
            line0_r    <= '0';
            phase      <= (others => '0');
            bob_r      <= (others => '0');
            breathe_r  <= (others => '0');
        elsif (rising_edge(clock)) then
            state      <= state_c;
            fs_d       <= frame_sync;
            pending    <= pending_c;
            angle      <= angle_c;
            fcount     <= fcount_c;
            shown      <= shown_c;
            sb_start_r <= sb_start_c;
            fs_start_r <= fs_start_c;
            line0_r    <= line0_c;
            phase      <= phase_c;
            bob_r      <= bob_c;
            breathe_r  <= breathe_c;
        end if;
    end process clocked_process;

    fsm_process : process (build, frame_sync, sb_done, fs_done, state, fs_d,
                           pending, angle, fcount, shown, phase, move_en,
                           bob_r, breathe_r)
        variable tri : unsigned(5 downto 0);
        variable t   : signed(6 downto 0);
        variable t5  : signed(9 downto 0);
    begin
        -- defaults: hold every register, no pulses
        state_c    <= state;
        pending_c  <= pending;
        angle_c    <= angle;
        fcount_c   <= fcount;
        shown_c    <= shown;
        sb_start_c <= '0';
        fs_start_c <= '0';
        line0_c    <= '0';
        phase_c    <= phase;
        bob_c      <= bob_r;
        breathe_c  <= breathe_r;

        -- movement offsets from the phase; latched when frame_setup starts
        -- (below), so they are steady for the whole frame
        if (phase(MOVE_PHASE_W - 1) = '0') then
            tri := phase(5 downto 0);                   -- rising
        else
            tri := not phase(5 downto 0);               -- falling: 63 - x
        end if;
        t  := signed(resize(tri, 7)) - 32;
        t5 := resize(t, 10) + shift_left(resize(t, 10), 2);   -- t * 5

        if (build = '1' and state /= S_EMPTY and state /= S_WAIT_VB) then
            pending_c <= '1';
        end if;

        case state is
            when S_EMPTY =>
                if (build = '1') then
                    sb_start_c <= '1';
                    state_c    <= S_BUILD;
                end if;

            when S_BUILD =>
                shown_c <= '0';
                if (sb_done = '1') then
                    angle_c  <= (others => '0');
                    fcount_c <= 0;
                    state_c  <= S_WAIT_VB;
                end if;

            when S_WAIT_VB =>
                if (build = '1' or pending = '1') then
                    pending_c  <= '0';
                    sb_start_c <= '1';
                    state_c    <= S_BUILD;
                elsif (frame_sync = '1' and fs_d = '0') then
                    fs_start_c <= '1';
                    state_c    <= S_SETUP;
                    if (move_en = '1') then
                        bob_c     <= resize(shift_right(t5, 4), BOB_W);
                        breathe_c <= resize(t, BREATHE_W) + resize(shift_right(t, 1), BREATHE_W);
                    else
                        bob_c     <= (others => '0');
                        breathe_c <= (others => '0');
                    end if;
                end if;

            when S_SETUP =>
                if (fs_done = '1') then
                    state_c <= S_LINE0;
                end if;

            when S_LINE0 =>
                line0_c <= '1';
                shown_c <= '1';
                phase_c <= phase + 1;
                if (fcount = FRAMES_PER_STEP - 1) then
                    fcount_c <= 0;
                    angle_c  <= angle + SPIN_STEP;
                else
                    fcount_c <= fcount + 1;
                end if;
                state_c <= S_WAIT_VB;

            when OTHERS =>
                state_c <= S_EMPTY;
        end case;
    end process fsm_process;

    sb_start  <= sb_start_r;
    fs_start  <= fs_start_r;
    line0     <= line0_r;
    ry        <= angle;
    obj_en    <= shown;
    div_shape <= '1' when state = S_BUILD else '0';
    bob       <= bob_r;
    breathe   <= breathe_r;

end architecture rtl;
