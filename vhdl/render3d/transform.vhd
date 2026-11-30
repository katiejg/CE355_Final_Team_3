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
-- Front-end FSM:  GRID_RD -> GRID_WAIT -> (not inside: SKIP)
--                 -> ROT1 -> ROT2 -> MOVE -> (behind near plane: SKIP)
--                 -> ISSUE_X -> ISSUE_Y -> next vertex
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
        done        : out std_logic
    );
end entity transform;

architecture rtl of transform is
    -- tag: [0] which (0 = x, 1 = y), [1] valid, [12:2] vertex address,
    --      [39:13] depth
    type state_t is (IDLE, GRID_RD, GRID_WAIT, ROT1, ROT2, MOVE, ISSUE_X, ISSUE_Y,
                     SKIP, NEXT_V, WAIT_DONE);
    signal state : state_t;

    signal v           : unsigned(VERT_AW - 1 downto 0);       -- layer & j & i
    signal front_done  : std_logic;
    signal written     : integer range 0 to 2 * GRID * GRID;
    signal x, y, z     : fix_t;
    signal x1, y1, z1  : fix_t;
    signal z2          : fix_t;
    signal qx          : signed(DIV_NUMER_W - 1 downto 0);     -- collector: x result

    function tag(which, valid : std_logic; addr : unsigned; depth : fix_t)
        return std_logic_vector is
    begin
        return std_logic_vector(resize(unsigned(depth(DEPTH_W - 1 downto 0)), DIV_TAG_W - 13))
               & std_logic_vector(addr) & valid & which;
    end function;
begin

    g_addr <= v(GRID_AW - 1 downto 0);                         -- j & i (layer ignored)

    -- ---- front end ----
    process (clock)
        variable gi, gj : signed(15 downto 0);
    begin
        if rising_edge(clock) then
            div_valid <= '0';
            if reset = '1' then
                state      <= IDLE;
                front_done <= '1';
            else
                case state is
                    when IDLE =>
                        if start = '1' then
                            v          <= (others => '0');
                            front_done <= '0';
                            state      <= GRID_RD;
                        end if;

                    when GRID_RD =>
                        state <= GRID_WAIT;

                    when GRID_WAIT =>
                        if g_data(24) = '0' then
                            state <= SKIP;
                        else
                            gi := resize(signed('0' & v(4 downto 0)), 16);
                            gj := resize(signed('0' & v(9 downto 5)), 16);
                            -- object space: px relative to the pivot, y up
                            x <= to_fix(resize(x0, 16) + shift_left(gi, to_integer(shift)) - resize(cx, 16));
                            y <= to_fix(resize(cy, 16) - resize(y0, 16) - shift_left(gj, to_integer(shift)));
                            if v(10) = '1' then
                                z <= resize(signed(g_data(23 downto 0)), 32);      --  h (back)
                            else
                                z <= -resize(signed(g_data(23 downto 0)), 32);     -- -h (front)
                            end if;
                            state <= ROT1;
                        end if;

                    when ROT1 =>                                -- rotate about Y
                        x1 <=  fmul(x, ca) + fmul(z, sa);
                        z1 <= -fmul(x, sa) + fmul(z, ca);
                        state <= ROT2;

                    when ROT2 =>                                -- rotate about X
                        y1 <= fmul(y, cb) - fmul(z1, sb);
                        z2 <= fmul(y, sb) + fmul(z1, cb);
                        state <= MOVE;

                    when MOVE =>                                -- translate
                        x1 <= x1 + to_fix(resize(cx, 16) - SCREEN_W / 2);
                        y1 <= y1 + to_fix(SCREEN_H / 2 - resize(cy, 16));
                        z2 <= z2 + to_fix(CAM_DIST);
                        if z2 + to_fix(CAM_DIST) < to_fix(NEAR_Z_PX) then
                            state <= SKIP;
                        else
                            state <= ISSUE_X;
                        end if;

                    -- FOCAL * x1 / z2, FOCAL = 2^FOCAL_LOG2
                    when ISSUE_X =>
                        div_valid <= '1';
                        div_numer <= shift_left(resize(x1, DIV_NUMER_W), FOCAL_LOG2);
                        div_denom <= z2;
                        div_tag   <= tag('0', '1', v, z2);
                        state     <= ISSUE_Y;

                    when ISSUE_Y =>
                        div_valid <= '1';
                        div_numer <= shift_left(resize(y1, DIV_NUMER_W), FOCAL_LOG2);
                        div_denom <= z2;
                        div_tag   <= tag('1', '1', v, z2);
                        state     <= NEXT_V;

                    -- Not drawn: one dummy entry (0 / 1) marked invalid
                    when SKIP =>
                        div_valid <= '1';
                        div_numer <= (others => '0');
                        div_denom <= to_signed(1, DIV_DENOM_W);
                        div_tag   <= tag('1', '0', v, to_signed(0, 32));
                        state     <= NEXT_V;

                    when NEXT_V =>
                        if v = 2 ** VERT_AW - 1 then
                            front_done <= '1';
                            state      <= WAIT_DONE;
                        else
                            v     <= v + 1;
                            state <= GRID_RD;
                        end if;

                    when WAIT_DONE =>
                        if written = 2 * GRID * GRID then state <= IDLE; end if;
                end case;
            end if;
        end if;
    end process;

    -- ---- collector ----
    process (clock)
        variable vt : vert_t;
    begin
        if rising_edge(clock) then
            v_we <= '0';
            done <= '0';
            if reset = '1' or (start = '1' and state = IDLE) then
                written <= 0;
            elsif div_done = '1' then
                if div_tag_out(0) = '0' then
                    qx <= div_q;                                     -- x: hold it
                else
                    if div_tag_out(1) = '1' then
                        vt.valid := '1';
                        vt.sx    := to_signed(SCREEN_W / 2, COORD_W) + qx(COORD_W - 1 downto 0);
                        vt.sy    := to_signed(SCREEN_H / 2, COORD_W) - div_q(COORD_W - 1 downto 0);
                        vt.z     := signed(div_tag_out(13 + DEPTH_W - 1 downto 13));
                    else
                        vt := VERT_NONE;
                    end if;
                    v_we    <= '1';
                    v_addr  <= unsigned(div_tag_out(12 downto 2));
                    v_data  <= pack_vert(vt);
                    written <= written + 1;
                    if written + 1 = 2 * GRID * GRID then done <= '1'; end if;
                end if;
            end if;
        end if;
    end process;

end architecture rtl;
