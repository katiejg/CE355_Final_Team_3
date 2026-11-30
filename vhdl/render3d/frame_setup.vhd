library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;
use work.fixed_pkg.all;

--------------------------------------------------------------------------
-- frame_setup -- every frame, in vertical blanking: sin/cos of the angles,
-- then transform, then tri_setup.  C reference: transform.c, tri_setup.c.
--
-- Owns the vertex store (2048 x 52) and the triangle RAM (3844 x 115) and
-- the group boxes. Their read ports go to line_renderer, which only reads
-- them outside setup (the control FSM makes sure of that).
--
-- FSM:  IDLE --start--> TRIG (4 sine reads: cos Y, sin Y, cos X, sin X)
--       -> XFORM (run transform) -> TRIS (run tri_setup) -> IDLE (done)
--------------------------------------------------------------------------
entity frame_setup is
    port (
        clock       : in  std_logic;
        reset       : in  std_logic;
        start       : in  std_logic;
        ry, rx      : in  unsigned(ANGLE_W - 1 downto 0);
        done        : out std_logic;
        -- shape (from shape_builder)
        x0, y0      : in  signed(COORD_W - 1 downto 0);
        cx, cy      : in  signed(COORD_W - 1 downto 0);
        shift       : in  unsigned(2 downto 0);
        g_addr      : out unsigned(GRID_AW - 1 downto 0);
        g_data      : in  std_logic_vector(GRID_DW - 1 downto 0);
        n_addr      : out unsigned(NORM_AW - 1 downto 0);
        n_data      : in  std_logic_vector(NORM_DW - 1 downto 0);
        -- shared divider
        div_valid   : out std_logic;
        div_numer   : out signed(DIV_NUMER_W - 1 downto 0);
        div_denom   : out signed(DIV_DENOM_W - 1 downto 0);
        div_tag     : out std_logic_vector(DIV_TAG_W - 1 downto 0);
        div_done    : in  std_logic;
        div_q       : in  signed(DIV_NUMER_W - 1 downto 0);
        div_tag_out : in  std_logic_vector(DIV_TAG_W - 1 downto 0);
        -- read ports for line_renderer (1-clock latency)
        lr_v_addr   : in  unsigned(VERT_AW - 1 downto 0);
        lr_v_data   : out std_logic_vector(VERT_DW - 1 downto 0);
        lr_t_addr   : in  unsigned(TRI_AW - 1 downto 0);
        lr_t_data   : out std_logic_vector(TRI_DW - 1 downto 0);
        groups      : out group_array_t;
        tri_count   : out unsigned(TRI_AW - 1 downto 0)
    );
end entity frame_setup;

architecture rtl of frame_setup is
    type state_t is (IDLE, TRIG_ADDR, TRIG_WAIT, XFORM, TRIS);
    signal state : state_t;
    signal go_x, go_t, dn_x, dn_t : std_logic;

    -- sine ROM
    signal sin_addr : unsigned(ANGLE_W - 1 downto 0);
    signal sin_val  : fix_t;
    signal tk       : integer range 0 to 3;
    type trig_t is array (0 to 3) of fix_t;
    signal trig     : trig_t;                                -- ca, sa, cb, sb

    -- per-block ports, muxed below
    signal xg_addr, tg_addr : unsigned(GRID_AW - 1 downto 0);
    signal x_dv, t_dv       : std_logic;
    signal x_dn, t_dn       : signed(DIV_NUMER_W - 1 downto 0);
    signal x_dd, t_dd       : signed(DIV_DENOM_W - 1 downto 0);
    signal x_dt, t_dt       : std_logic_vector(DIV_TAG_W - 1 downto 0);
    signal x_done, t_done   : std_logic;      -- divider result, for the running block only

    -- vertex store
    signal v_we       : std_logic;
    signal v_wr_addr, v_rd_ts, v_rd_mux : unsigned(VERT_AW - 1 downto 0);
    signal v_wr_data, v_rd_data : std_logic_vector(VERT_DW - 1 downto 0);
    -- triangle RAM
    signal t_we       : std_logic;
    signal t_wr_addr  : unsigned(TRI_AW - 1 downto 0);
    signal t_wr_data  : std_logic_vector(TRI_DW - 1 downto 0);
begin

    -- ---- control ----
    -- Angle order: cos Y = sin(ry + 64), sin Y, cos X = sin(rx + 64), sin X
    with tk select sin_addr <=
        ry + 64 when 0,
        ry      when 1,
        rx + 64 when 2,
        rx      when others;

    process (clock)
    begin
        if rising_edge(clock) then
            go_x <= '0'; go_t <= '0'; done <= '0';
            if reset = '1' then
                state <= IDLE;
            else
                case state is
                    when IDLE =>
                        if start = '1' then tk <= 0; state <= TRIG_ADDR; end if;
                    when TRIG_ADDR =>
                        state <= TRIG_WAIT;
                    when TRIG_WAIT =>
                        trig(tk) <= sin_val;
                        if tk = 3 then go_x <= '1'; state <= XFORM;
                        else tk <= tk + 1; state <= TRIG_ADDR; end if;
                    when XFORM =>
                        if dn_x = '1' then go_t <= '1'; state <= TRIS; end if;
                    when TRIS =>
                        if dn_t = '1' then done <= '1'; state <= IDLE; end if;
                end case;
            end if;
        end if;
    end process;

    u_sin : entity work.sin_rom port map (clock, sin_addr, sin_val);

    u_xform : entity work.transform
        port map (clock, reset, go_x, trig(0), trig(1), trig(2), trig(3),
                  x0, y0, cx, cy, shift, xg_addr, g_data,
                  x_dv, x_dn, x_dd, x_dt, x_done, div_q, div_tag_out,
                  v_we, v_wr_addr, v_wr_data, dn_x);

    u_tris : entity work.tri_setup
        port map (clock, reset, go_t, trig(0), trig(1), trig(2), trig(3),
                  tg_addr, g_data, v_rd_ts, v_rd_data, n_addr, n_data,
                  t_dv, t_dn, t_dd, t_dt, t_done, div_q, div_tag_out,
                  t_we, t_wr_addr, t_wr_data, groups, tri_count, dn_t);

    -- ---- muxes: transform runs first, then tri_setup ----
    -- Each collector only sees divider results while its own block runs,
    -- so an idle collector can't write stale data.
    x_done    <= div_done when state = XFORM else '0';
    t_done    <= div_done when state = TRIS  else '0';
    g_addr    <= xg_addr when state = XFORM else tg_addr;
    div_valid <= x_dv    when state = XFORM else t_dv;
    div_numer <= x_dn    when state = XFORM else t_dn;
    div_denom <= x_dd    when state = XFORM else t_dd;
    div_tag   <= x_dt    when state = XFORM else t_dt;

    -- Vertex store read port: tri_setup during TRIS, line_renderer otherwise
    v_rd_mux  <= v_rd_ts when state = TRIS else lr_v_addr;
    lr_v_data <= v_rd_data;

    u_v_ram : entity work.bram
        generic map (2 ** VERT_AW, VERT_AW, VERT_DW)
        port map (clock, std_logic_vector(v_rd_mux), std_logic_vector(v_wr_addr), v_we,
                  v_rd_data, v_wr_data);

    u_t_ram : entity work.bram
        generic map (MAX_TRIS, TRI_AW, TRI_DW)
        port map (clock, std_logic_vector(lr_t_addr), std_logic_vector(t_wr_addr), t_we,
                  lr_t_data, t_wr_data);

end architecture rtl;
