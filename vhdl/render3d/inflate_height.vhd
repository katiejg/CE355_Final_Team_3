library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- inflate_height -- second half of inflate: chamfer distance, then heights.
-- C reference: inflate.c from "chamfer distance: forward pass" to the end.
--
-- Distance RAM in: DIST_INF inside, 0 outside (from inflate_mask).
--   Forward pass  (vertex 0 -> 1023): inside d = min over left, up (+2),
--                 up-left, up-right (+3)
--   Backward pass (1023 -> 0):        inside d = min(d, right, down (+2),
--                 down-right, down-left (+3))
--   Neighbours off the grid count as 0 (outside).
--   Heights: e = d - 3 (0 if d <= 3), h = k * sqrt((e << shift) << 31)
--   k is the puffiness (input; INFLATE_K = 6 by default, at most 8)
--   Grid RAM out: inside & h  (inside = d /= 0).
--
-- FSM (two-process, one vertex at a time):
--   S_SELF_ADDR -> S_SELF_WAIT -> (outside: S_NEXT_V)
--   -> S_NB_ADDR <-> S_NB_WAIT for the 4 neighbours of this pass -> S_WRITE_D
--   HEIGHT pass: S_SELF_ADDR -> S_SELF_WAIT -> S_SQ_ISSUE -> S_SQ_WAIT
--   -> S_WRITE_G.  S_NEXT_V picks the next vertex or pass; S_FINISH at the end.
--------------------------------------------------------------------------
entity inflate_height is
    port (
        clock       : in  std_logic;
        reset       : in  std_logic;
        start       : in  std_logic;
        shift       : in  unsigned(2 downto 0);
        -- distance RAM (1-clock read latency)
        d_rd_addr   : out unsigned(GRID_AW - 1 downto 0);
        d_rd_data   : in  unsigned(DIST_W - 1 downto 0);
        d_we        : out std_logic;
        d_wr_addr   : out unsigned(GRID_AW - 1 downto 0);
        d_wr_data   : out unsigned(DIST_W - 1 downto 0);
        -- square root unit
        sq_valid    : out std_logic;
        sq_radicand : out unsigned(SQRT_IN_W - 1 downto 0);
        sq_done     : in  std_logic;
        sq_root     : in  unsigned(SQRT_OUT_W - 1 downto 0);
        -- grid RAM write port
        g_we        : out std_logic;
        g_addr      : out unsigned(GRID_AW - 1 downto 0);
        g_data      : out std_logic_vector(GRID_DW - 1 downto 0);
        done        : out std_logic;
        -- puffiness (held for the whole build)
        k           : in  unsigned(3 downto 0) := to_unsigned(INFLATE_K, 4)
    );
end entity inflate_height;

architecture rtl of inflate_height is
    type pass_t is (FWD, BWD, HEIGHT);
    type state_t is (S_IDLE, S_SELF_ADDR, S_SELF_WAIT, S_NB_ADDR, S_NB_WAIT, S_WRITE_D,
                     S_SQ_ISSUE, S_SQ_WAIT, S_WRITE_G, S_NEXT_V, S_FINISH);
    signal state, state_c : state_t;
    signal pass, pass_c   : pass_t;

    signal v, v_c           : integer range 0 to GRID * GRID - 1;
    signal nk, nk_c         : integer range 0 to 3;                  -- neighbour index
    signal d, d_c           : integer range 0 to 1023;               -- running minimum
    signal self_d, self_d_c : integer range 0 to 255;
    -- registered outputs
    signal d_we_r, d_we_c           : std_logic;
    signal d_wr_addr_r, d_wr_addr_c : unsigned(GRID_AW - 1 downto 0);
    signal d_wr_data_r, d_wr_data_c : unsigned(DIST_W - 1 downto 0);
    signal sq_valid_r, sq_valid_c   : std_logic;
    signal sq_rad_r, sq_rad_c       : unsigned(SQRT_IN_W - 1 downto 0);
    signal g_we_r, g_we_c           : std_logic;
    signal g_addr_r, g_addr_c       : unsigned(GRID_AW - 1 downto 0);
    signal g_data_r, g_data_c       : std_logic_vector(GRID_DW - 1 downto 0);
    signal done_r, done_c           : std_logic;

    -- Neighbour nk of the current pass: column/row offset and cost
    type off_t is array (0 to 3) of integer;
    constant FWD_DI  : off_t := (-1,  0, -1,  1);
    constant FWD_DJ  : off_t := ( 0, -1, -1, -1);
    constant BWD_DI  : off_t := ( 1,  0,  1, -1);
    constant BWD_DJ  : off_t := ( 0,  1,  1,  1);
    constant COST    : off_t := ( 2,  2,  3,  3);

    signal ni, nj : integer range -1 to GRID;               -- neighbour position
begin

    -- Neighbour position for this pass
    ni <= (v mod GRID) + FWD_DI(nk) when pass = FWD else (v mod GRID) + BWD_DI(nk);
    nj <= (v / GRID)   + FWD_DJ(nk) when pass = FWD else (v / GRID)   + BWD_DJ(nk);

    d_rd_addr <= to_unsigned(nj * GRID + ni, GRID_AW)
                     when state = S_NB_ADDR and ni >= 0 and ni < GRID and nj >= 0 and nj < GRID
                 else to_unsigned(v, GRID_AW);

    clocked_process : process (clock, reset)
    begin
        if (reset = '1') then
            state       <= S_IDLE;
            pass        <= FWD;
            v           <= 0;
            nk          <= 0;
            d           <= 0;
            self_d      <= 0;
            d_we_r      <= '0';
            d_wr_addr_r <= (others => '0');
            d_wr_data_r <= (others => '0');
            sq_valid_r  <= '0';
            sq_rad_r    <= (others => '0');
            g_we_r      <= '0';
            g_addr_r    <= (others => '0');
            g_data_r    <= (others => '0');
            done_r      <= '0';
        elsif (rising_edge(clock)) then
            state       <= state_c;
            pass        <= pass_c;
            v           <= v_c;
            nk          <= nk_c;
            d           <= d_c;
            self_d      <= self_d_c;
            d_we_r      <= d_we_c;
            d_wr_addr_r <= d_wr_addr_c;
            d_wr_data_r <= d_wr_data_c;
            sq_valid_r  <= sq_valid_c;
            sq_rad_r    <= sq_rad_c;
            g_we_r      <= g_we_c;
            g_addr_r    <= g_addr_c;
            g_data_r    <= g_data_c;
            done_r      <= done_c;
        end if;
    end process clocked_process;

    fsm_process : process (start, shift, d_rd_data, sq_done, sq_root, state,
                           pass, v, nk, d, self_d, d_wr_addr_r, d_wr_data_r,
                           sq_rad_r, g_addr_r, g_data_r, ni, nj, k)
        variable e : integer range 0 to 255;
    begin
        -- defaults: hold every register, no pulses
        state_c     <= state;
        pass_c      <= pass;
        v_c         <= v;
        nk_c        <= nk;
        d_c         <= d;
        self_d_c    <= self_d;
        d_we_c      <= '0';
        d_wr_addr_c <= d_wr_addr_r;
        d_wr_data_c <= d_wr_data_r;
        sq_valid_c  <= '0';
        sq_rad_c    <= sq_rad_r;
        g_we_c      <= '0';
        g_addr_c    <= g_addr_r;
        g_data_c    <= g_data_r;
        done_c      <= '0';

        case state is
            when S_IDLE =>
                if (start = '1') then
                    pass_c  <= FWD;
                    v_c     <= 0;
                    state_c <= S_SELF_ADDR;
                end if;

            when S_SELF_ADDR =>
                state_c <= S_SELF_WAIT;

            when S_SELF_WAIT =>
                self_d_c <= to_integer(d_rd_data);
                if (pass = HEIGHT) then
                    state_c <= S_SQ_ISSUE;
                elsif (d_rd_data = 0) then
                    state_c <= S_NEXT_V;                         -- outside: stays 0
                else
                    nk_c <= 0;
                    if (pass = FWD) then d_c <= 1023; else d_c <= to_integer(d_rd_data); end if;
                    state_c <= S_NB_ADDR;
                end if;

            -- Off-grid neighbours are 0: no read needed
            when S_NB_ADDR =>
                if (ni < 0 or ni >= GRID or nj < 0 or nj >= GRID) then
                    if (COST(nk) < d) then d_c <= COST(nk); end if;
                    if (nk = 3) then state_c <= S_WRITE_D; else nk_c <= nk + 1; end if;
                else
                    state_c <= S_NB_WAIT;
                end if;

            when S_NB_WAIT =>
                if (to_integer(d_rd_data) + COST(nk) < d) then
                    d_c <= to_integer(d_rd_data) + COST(nk);
                end if;
                if (nk = 3) then
                    state_c <= S_WRITE_D;
                else
                    nk_c    <= nk + 1;
                    state_c <= S_NB_ADDR;
                end if;

            when S_WRITE_D =>
                d_we_c      <= '1';
                d_wr_addr_c <= to_unsigned(v, GRID_AW);
                if (d > 255) then d_wr_data_c <= (others => '1');
                else d_wr_data_c <= to_unsigned(d, DIST_W); end if;
                state_c <= S_NEXT_V;

            when S_SQ_ISSUE =>
                if (self_d = 0) then
                    state_c <= S_WRITE_G;                        -- outside: h = 0
                else
                    if (self_d > 3) then e := self_d - 3; else e := 0; end if;
                    sq_rad_c   <= shift_left(resize(to_unsigned(e, 8), SQRT_IN_W),
                                             to_integer(shift) + 31);
                    sq_valid_c <= '1';
                    state_c    <= S_SQ_WAIT;
                end if;

            when S_SQ_WAIT =>
                if (sq_done = '1') then
                    g_data_c <= '1' & std_logic_vector(
                                resize(k * sq_root, HEIGHT_W));
                    state_c  <= S_WRITE_G;
                end if;

            when S_WRITE_G =>
                g_we_c   <= '1';
                g_addr_c <= to_unsigned(v, GRID_AW);
                if (self_d = 0) then g_data_c <= (others => '0'); end if;
                state_c  <= S_NEXT_V;

            -- Next vertex in this pass's order, or the next pass
            when S_NEXT_V =>
                state_c <= S_SELF_ADDR;
                case pass is
                    when FWD =>
                        if (v = GRID * GRID - 1) then pass_c <= BWD; else v_c <= v + 1; end if;
                    when BWD =>
                        if (v = 0) then pass_c <= HEIGHT; else v_c <= v - 1; end if;
                    when HEIGHT =>
                        if (v = GRID * GRID - 1) then state_c <= S_FINISH; else v_c <= v + 1; end if;
                end case;

            when S_FINISH =>
                done_c  <= '1';
                state_c <= S_IDLE;

            when OTHERS =>
                state_c <= S_IDLE;
        end case;
    end process fsm_process;

    d_we        <= d_we_r;
    d_wr_addr   <= d_wr_addr_r;
    d_wr_data   <= d_wr_data_r;
    sq_valid    <= sq_valid_r;
    sq_radicand <= sq_rad_r;
    g_we        <= g_we_r;
    g_addr      <= g_addr_r;
    g_data      <= g_data_r;
    done        <= done_r;

end architecture rtl;
