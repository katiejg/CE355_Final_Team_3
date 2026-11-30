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
--   Heights: e = d - 3 (0 if d <= 3), h = INFLATE_K * sqrt((e << shift) << 31)
--   Grid RAM out: inside & h  (inside = d /= 0).
--
-- FSM (one vertex at a time):
--   SELF_ADDR -> SELF_WAIT -> (outside: next vertex)
--   -> NB_ADDR <-> NB_WAIT for the 4 neighbours of this pass -> WRITE_D
--   HEIGHT pass: SELF_ADDR -> SELF_WAIT -> SQ_ISSUE -> SQ_WAIT -> WRITE_G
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
        done        : out std_logic
    );
end entity inflate_height;

architecture rtl of inflate_height is
    type pass_t is (FWD, BWD, HEIGHT);
    type state_t is (IDLE, SELF_ADDR, SELF_WAIT, NB_ADDR, NB_WAIT, WRITE_D,
                     SQ_ISSUE, SQ_WAIT, WRITE_G, NEXT_V, FINISH);
    signal state : state_t;
    signal pass  : pass_t;

    signal v      : integer range 0 to GRID * GRID - 1;
    signal nk     : integer range 0 to 3;                    -- neighbour index
    signal d      : integer range 0 to 1023;                 -- running minimum
    signal self_d : integer range 0 to 255;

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
                     when state = NB_ADDR and ni >= 0 and ni < GRID and nj >= 0 and nj < GRID
                 else to_unsigned(v, GRID_AW);

    process (clock)
        variable e : integer range 0 to 255;
    begin
        if rising_edge(clock) then
            d_we     <= '0';
            g_we     <= '0';
            sq_valid <= '0';
            done     <= '0';
            if reset = '1' then
                state <= IDLE;
            else
                case state is
                    when IDLE =>
                        if start = '1' then
                            pass  <= FWD;
                            v     <= 0;
                            state <= SELF_ADDR;
                        end if;

                    when SELF_ADDR =>
                        state <= SELF_WAIT;

                    when SELF_WAIT =>
                        self_d <= to_integer(d_rd_data);
                        if pass = HEIGHT then
                            state <= SQ_ISSUE;
                        elsif d_rd_data = 0 then
                            state <= NEXT_V;                         -- outside: stays 0
                        else
                            nk <= 0;
                            if pass = FWD then d <= 1023; else d <= to_integer(d_rd_data); end if;
                            state <= NB_ADDR;
                        end if;

                    -- Off-grid neighbours are 0: no read needed
                    when NB_ADDR =>
                        if ni < 0 or ni >= GRID or nj < 0 or nj >= GRID then
                            if COST(nk) < d then d <= COST(nk); end if;
                            if nk = 3 then state <= WRITE_D; else nk <= nk + 1; end if;
                        else
                            state <= NB_WAIT;
                        end if;

                    when NB_WAIT =>
                        if to_integer(d_rd_data) + COST(nk) < d then
                            d <= to_integer(d_rd_data) + COST(nk);
                        end if;
                        if nk = 3 then
                            state <= WRITE_D;
                        else
                            nk    <= nk + 1;
                            state <= NB_ADDR;
                        end if;

                    when WRITE_D =>
                        d_we      <= '1';
                        d_wr_addr <= to_unsigned(v, GRID_AW);
                        if d > 255 then d_wr_data <= (others => '1');
                        else d_wr_data <= to_unsigned(d, DIST_W); end if;
                        state <= NEXT_V;

                    when SQ_ISSUE =>
                        if self_d = 0 then
                            state <= WRITE_G;                        -- outside: h = 0
                        else
                            if self_d > 3 then e := self_d - 3; else e := 0; end if;
                            sq_radicand <= shift_left(resize(to_unsigned(e, 8), SQRT_IN_W),
                                                      to_integer(shift) + 31);
                            sq_valid <= '1';
                            state    <= SQ_WAIT;
                        end if;

                    when SQ_WAIT =>
                        if sq_done = '1' then
                            g_data <= '1' & std_logic_vector(
                                      resize(to_unsigned(INFLATE_K, 4) * sq_root, HEIGHT_W));
                            state  <= WRITE_G;
                        end if;

                    when WRITE_G =>
                        g_we   <= '1';
                        g_addr <= to_unsigned(v, GRID_AW);
                        if self_d = 0 then g_data <= (others => '0'); end if;
                        state  <= NEXT_V;

                    -- Next vertex in this pass's order, or the next pass
                    when NEXT_V =>
                        state <= SELF_ADDR;
                        case pass is
                            when FWD =>
                                if v = GRID * GRID - 1 then pass <= BWD; else v <= v + 1; end if;
                            when BWD =>
                                if v = 0 then pass <= HEIGHT; else v <= v - 1; end if;
                            when HEIGHT =>
                                if v = GRID * GRID - 1 then state <= FINISH; else v <= v + 1; end if;
                        end case;

                    when FINISH =>
                        done  <= '1';
                        state <= IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
