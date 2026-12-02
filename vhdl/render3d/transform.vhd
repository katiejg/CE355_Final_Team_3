library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;
use work.fixed_pkg.all;

--------------------------------------------------------------------------
-- transform -- rotate, translate and project every grid vertex (front and
-- back surface) into the vertex store.  C reference: transform.c.
--
-- Two halves that run at the same time:
--   front end: for each vertex, read its grid word, rotate (Y then X),
--     translate, then issue the x and y perspective divides on consecutive
--     clocks. Vertices that aren't drawn issue one dummy "invalid" entry
--     instead, so every vertex comes back through the divider in order.
--   collector: as results come back, the first (x) is held, the second
--     (y) completes the vertex and writes it to the vertex store.
-- The tag carries everything the collector needs: which half (x/y),
-- valid, vertex address and depth.
--
-- Two-process: fsm_process (front end) and collect_process (collector)
-- compute next values *_c; clocked_process registers both.
--
-- Front-end FSM:  S_GRID_RD -> S_GRID_WAIT -> (not inside: S_SKIP)
--                 -> S_ROT1 -> S_ROT2 -> S_MOVE -> (behind near plane: S_SKIP)
--                 -> S_ISSUE_X -> S_ISSUE_Y -> S_NEXT_V -> next vertex, or
--                 S_WAIT_DONE (until the collector has written all 2048)
--
-- Movement (switch SW6, from render_ctrl, constant for the whole frame):
--   bob     -- added to every vertex's screen y (pixels, + = down)
--   breathe -- added to the camera distance (pixels, - = closer = bigger)
-- Both are 0 when movement is off, which gives exactly transform.c.
--------------------------------------------------------------------------
entity transform is
    port (
        clock       : in  std_logic;
        reset       : in  std_logic;
        start       : in  std_logic;
        ca, sa      : in  fix_t;                               -- cos/sin of Y angle
        cb, sb      : in  fix_t;                               -- cos/sin of X angle
        x0, y0      : in  signed(COORD_W - 1 downto 0);
        cx, cy      : in  signed(COORD_W - 1 downto 0);
        shift       : in  unsigned(2 downto 0);
        -- grid RAM read port (1-clock latency)
        g_addr      : out unsigned(GRID_AW - 1 downto 0);
        g_data      : in  std_logic_vector(GRID_DW - 1 downto 0);
        -- shared divider
        div_valid   : out std_logic;
        div_numer   : out signed(DIV_NUMER_W - 1 downto 0);
        div_denom   : out signed(DIV_DENOM_W - 1 downto 0);
        div_tag     : out std_logic_vector(DIV_TAG_W - 1 downto 0);
        div_done    : in  std_logic;
        div_q       : in  signed(DIV_NUMER_W - 1 downto 0);
        div_tag_out : in  std_logic_vector(DIV_TAG_W - 1 downto 0);
        -- vertex store write port
        v_we        : out std_logic;
        v_addr      : out unsigned(VERT_AW - 1 downto 0);
        v_data      : out std_logic_vector(VERT_DW - 1 downto 0);
        done        : out std_logic;
        -- movement offsets for this frame (0 = still)
        bob         : in  signed(BOB_W - 1 downto 0)     := (others => '0');
        breathe     : in  signed(BREATHE_W - 1 downto 0) := (others => '0')
    );
end entity transform;

architecture rtl of transform is
    -- tag: [0] which (0 = x, 1 = y), [1] valid, [12:2] vertex address,
    --      [39:13] depth
    type state_t is (S_IDLE, S_GRID_RD, S_GRID_WAIT, S_ROT1, S_ROT2, S_MOVE,
                     S_ISSUE_X, S_ISSUE_Y, S_SKIP, S_NEXT_V, S_WAIT_DONE);
    signal state, state_c : state_t;

    -- front end
    signal v, v_c             : unsigned(VERT_AW - 1 downto 0);       -- layer & j & i
    signal x, x_c, y, y_c, z, z_c       : fix_t;
    signal x1, x1_c, y1, y1_c, z1, z1_c : fix_t;
    signal z2, z2_c           : fix_t;
    signal div_valid_r, div_valid_c : std_logic;
    signal div_numer_r, div_numer_c : signed(DIV_NUMER_W - 1 downto 0);
    signal div_denom_r, div_denom_c : signed(DIV_DENOM_W - 1 downto 0);
    signal div_tag_r, div_tag_c     : std_logic_vector(DIV_TAG_W - 1 downto 0);
    -- collector
    -- +1 headroom: in simulation the combinational process can briefly see
    -- the new count with the previous clock's div_done (a delta cycle) and
    -- compute one past the end; that value never gets registered.
    signal written, written_c : integer range 0 to 2 * GRID * GRID + 1;
    signal qx, qx_c           : signed(DIV_NUMER_W - 1 downto 0);     -- x result
    signal v_we_r, v_we_c     : std_logic;
    signal v_addr_r, v_addr_c : unsigned(VERT_AW - 1 downto 0);
    signal v_data_r, v_data_c : std_logic_vector(VERT_DW - 1 downto 0);
    signal done_r, done_c     : std_logic;

    function tag(which, valid : std_logic; addr : unsigned; depth : fix_t)
        return std_logic_vector is
    begin
        return std_logic_vector(resize(unsigned(depth(DEPTH_W - 1 downto 0)), DIV_TAG_W - 13))
               & std_logic_vector(addr) & valid & which;
    end function;
begin

    g_addr <= v(GRID_AW - 1 downto 0);                         -- j & i (layer ignored)

    clocked_process : process (clock, reset)
    begin
        if (reset = '1') then
            state       <= S_IDLE;
            v           <= (others => '0');
            x  <= (others => '0');  y  <= (others => '0');  z  <= (others => '0');
            x1 <= (others => '0');  y1 <= (others => '0');  z1 <= (others => '0');
            z2          <= (others => '0');
            div_valid_r <= '0';
            div_numer_r <= (others => '0');
            div_denom_r <= (others => '0');
            div_tag_r   <= (others => '0');
            written     <= 0;
            qx          <= (others => '0');
            v_we_r      <= '0';
            v_addr_r    <= (others => '0');
            v_data_r    <= (others => '0');
            done_r      <= '0';
        elsif (rising_edge(clock)) then
            state       <= state_c;
            v           <= v_c;
            x  <= x_c;   y  <= y_c;   z  <= z_c;
            x1 <= x1_c;  y1 <= y1_c;  z1 <= z1_c;
            z2          <= z2_c;
            div_valid_r <= div_valid_c;
            div_numer_r <= div_numer_c;
            div_denom_r <= div_denom_c;
            div_tag_r   <= div_tag_c;
            written     <= written_c;
            qx          <= qx_c;
            v_we_r      <= v_we_c;
            v_addr_r    <= v_addr_c;
            v_data_r    <= v_data_c;
            done_r      <= done_c;
        end if;
    end process clocked_process;

    -- ---- front end ----
    fsm_process : process (start, ca, sa, cb, sb, x0, y0, cx, cy, shift, g_data,
                           state, v, x, y, z, x1, y1, z1, z2, div_numer_r,
                           div_denom_r, div_tag_r, written, breathe)
        variable gi, gj : signed(15 downto 0);
    begin
        -- defaults: hold every register, no pulses
        state_c     <= state;
        v_c         <= v;
        x_c  <= x;   y_c  <= y;   z_c  <= z;
        x1_c <= x1;  y1_c <= y1;  z1_c <= z1;
        z2_c        <= z2;
        div_valid_c <= '0';
        div_numer_c <= div_numer_r;
        div_denom_c <= div_denom_r;
        div_tag_c   <= div_tag_r;

        case state is
            when S_IDLE =>
                if (start = '1') then
                    v_c     <= (others => '0');
                    state_c <= S_GRID_RD;
                end if;

            when S_GRID_RD =>
                state_c <= S_GRID_WAIT;

            when S_GRID_WAIT =>
                if (g_data(24) = '0') then
                    state_c <= S_SKIP;
                else
                    gi := resize(signed('0' & v(4 downto 0)), 16);
                    gj := resize(signed('0' & v(9 downto 5)), 16);
                    -- object space: px relative to the pivot, y up
                    x_c <= to_fix(resize(x0, 16) + shift_left(gi, to_integer(shift)) - resize(cx, 16));
                    y_c <= to_fix(resize(cy, 16) - resize(y0, 16) - shift_left(gj, to_integer(shift)));
                    if (v(10) = '1') then
                        z_c <= resize(signed(g_data(23 downto 0)), 32);      --  h (back)
                    else
                        z_c <= -resize(signed(g_data(23 downto 0)), 32);     -- -h (front)
                    end if;
                    state_c <= S_ROT1;
                end if;

            when S_ROT1 =>                                      -- rotate about Y
                x1_c    <=  fmul(x, ca) + fmul(z, sa);
                z1_c    <= -fmul(x, sa) + fmul(z, ca);
                state_c <= S_ROT2;

            when S_ROT2 =>                                      -- rotate about X
                y1_c    <= fmul(y, cb) - fmul(z1, sb);
                z2_c    <= fmul(y, sb) + fmul(z1, cb);
                state_c <= S_MOVE;

            when S_MOVE =>                                      -- translate
                x1_c <= x1 + to_fix(resize(cx, 16) - SCREEN_W / 2);
                y1_c <= y1 + to_fix(SCREEN_H / 2 - resize(cy, 16));
                z2_c <= z2 + to_fix(CAM_DIST) + to_fix(breathe);
                if (z2 + to_fix(CAM_DIST) + to_fix(breathe) < to_fix(NEAR_Z_PX)) then
                    state_c <= S_SKIP;
                else
                    state_c <= S_ISSUE_X;
                end if;

            -- FOCAL * x1 / z2, FOCAL = 2^FOCAL_LOG2
            when S_ISSUE_X =>
                div_valid_c <= '1';
                div_numer_c <= shift_left(resize(x1, DIV_NUMER_W), FOCAL_LOG2);
                div_denom_c <= z2;
                div_tag_c   <= tag('0', '1', v, z2);
                state_c     <= S_ISSUE_Y;

            when S_ISSUE_Y =>
                div_valid_c <= '1';
                div_numer_c <= shift_left(resize(y1, DIV_NUMER_W), FOCAL_LOG2);
                div_denom_c <= z2;
                div_tag_c   <= tag('1', '1', v, z2);
                state_c     <= S_NEXT_V;

            -- Not drawn: one dummy entry (0 / 1) marked invalid
            when S_SKIP =>
                div_valid_c <= '1';
                div_numer_c <= (others => '0');
                div_denom_c <= to_signed(1, DIV_DENOM_W);
                div_tag_c   <= tag('1', '0', v, to_signed(0, 32));
                state_c     <= S_NEXT_V;

            when S_NEXT_V =>
                if (v = 2 ** VERT_AW - 1) then
                    state_c <= S_WAIT_DONE;
                else
                    v_c     <= v + 1;
                    state_c <= S_GRID_RD;
                end if;

            when S_WAIT_DONE =>
                if (written = 2 * GRID * GRID) then state_c <= S_IDLE; end if;

            when OTHERS =>
                state_c <= S_IDLE;
        end case;
    end process fsm_process;

    -- ---- collector ----
    collect_process : process (start, div_done, div_q, div_tag_out, state,
                               written, qx, v_addr_r, v_data_r, bob)
        variable vt : vert_t;
    begin
        -- defaults: hold every register, no pulses
        written_c <= written;
        qx_c      <= qx;
        v_we_c    <= '0';
        v_addr_c  <= v_addr_r;
        v_data_c  <= v_data_r;
        done_c    <= '0';

        if (start = '1' and state = S_IDLE) then
            written_c <= 0;
        elsif (div_done = '1') then
            if (div_tag_out(0) = '0') then
                qx_c <= div_q;                                       -- x: hold it
            else
                if (div_tag_out(1) = '1') then
                    vt.valid := '1';
                    vt.sx    := to_signed(SCREEN_W / 2, COORD_W) + qx(COORD_W - 1 downto 0);
                    vt.sy    := to_signed(SCREEN_H / 2, COORD_W) - div_q(COORD_W - 1 downto 0)
                                + resize(bob, COORD_W);
                    vt.z     := signed(div_tag_out(13 + DEPTH_W - 1 downto 13));
                else
                    vt := VERT_NONE;
                end if;
                v_we_c    <= '1';
                v_addr_c  <= unsigned(div_tag_out(12 downto 2));
                v_data_c  <= pack_vert(vt);
                written_c <= written + 1;
                if (written + 1 = 2 * GRID * GRID) then done_c <= '1'; end if;
            end if;
        end if;
    end process collect_process;

    div_valid <= div_valid_r;
    div_numer <= div_numer_r;
    div_denom <= div_denom_r;
    div_tag   <= div_tag_r;
    v_we      <= v_we_r;
    v_addr    <= v_addr_r;
    v_data    <= v_data_r;
    done      <= done_r;

end architecture rtl;
