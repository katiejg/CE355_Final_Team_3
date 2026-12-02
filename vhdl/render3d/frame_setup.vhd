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
-- FSM (two-process):  S_IDLE --start--> (S_TRIG_ADDR <-> S_TRIG_WAIT) x4
--       (sine reads: cos Y, sin Y, cos X, sin X) -> S_XFORM (run transform)
--       -> S_TRIS (run tri_setup) -> S_IDLE (done)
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
        tri_count   : out unsigned(TRI_AW - 1 downto 0);
        -- per-shape colour and this frame's movement (defaults: as before)
        rgb         : in  std_logic_vector(23 downto 0)  := PALETTE(0);
        bob         : in  signed(BOB_W - 1 downto 0)     := (others => '0');
        breathe     : in  signed(BREATHE_W - 1 downto 0) := (others => '0')
    );
end entity frame_setup;

architecture rtl of frame_setup is
    type state_t is (S_IDLE, S_TRIG_ADDR, S_TRIG_WAIT, S_XFORM, S_TRIS);
    signal state, state_c : state_t;
    signal go_x, go_x_c, go_t, go_t_c : std_logic;          -- start pulses
    signal done_r, done_c : std_logic;
    signal dn_x, dn_t     : std_logic;

    -- sine ROM
    signal sin_addr : unsigned(ANGLE_W - 1 downto 0);
    signal sin_val  : fix_t;
    signal tk, tk_c : integer range 0 to 3;
    type trig_t is array (0 to 3) of fix_t;
    signal trig, trig_c : trig_t;                            -- ca, sa, cb, sb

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

    clocked_process : process (clock, reset)
    begin
        if (reset = '1') then
            state  <= S_IDLE;
            tk     <= 0;
            trig   <= (others => (others => '0'));
            go_x   <= '0';
            go_t   <= '0';
            done_r <= '0';
        elsif (rising_edge(clock)) then
            state  <= state_c;
            tk     <= tk_c;
            trig   <= trig_c;
            go_x   <= go_x_c;
            go_t   <= go_t_c;
            done_r <= done_c;
        end if;
    end process clocked_process;

    fsm_process : process (start, state, dn_x, dn_t, sin_val, tk, trig)
    begin
        -- defaults: hold every register, no pulses
        state_c <= state;
        tk_c    <= tk;
        trig_c  <= trig;
        go_x_c  <= '0';
        go_t_c  <= '0';
        done_c  <= '0';

        case state is
            when S_IDLE =>
                if (start = '1') then
                    tk_c    <= 0;
                    state_c <= S_TRIG_ADDR;
                end if;

            when S_TRIG_ADDR =>
                state_c <= S_TRIG_WAIT;

            when S_TRIG_WAIT =>
                trig_c(tk) <= sin_val;
                if (tk = 3) then
                    go_x_c  <= '1';
                    state_c <= S_XFORM;
                else
                    tk_c    <= tk + 1;
                    state_c <= S_TRIG_ADDR;
                end if;

            when S_XFORM =>
                if (dn_x = '1') then
                    go_t_c  <= '1';
                    state_c <= S_TRIS;
                end if;

            when S_TRIS =>
                if (dn_t = '1') then
                    done_c  <= '1';
                    state_c <= S_IDLE;
                end if;

            when OTHERS =>
                state_c <= S_IDLE;
        end case;
    end process fsm_process;

    done <= done_r;

    u_sin : entity work.sin_rom port map (clock, sin_addr, sin_val);

    u_xform : entity work.transform
        port map (clock, reset, go_x, trig(0), trig(1), trig(2), trig(3),
                  x0, y0, cx, cy, shift, xg_addr, g_data,
                  x_dv, x_dn, x_dd, x_dt, x_done, div_q, div_tag_out,
                  v_we, v_wr_addr, v_wr_data, dn_x, bob, breathe);

    u_tris : entity work.tri_setup
        port map (clock, reset, go_t, trig(0), trig(1), trig(2), trig(3),
                  tg_addr, g_data, v_rd_ts, v_rd_data, n_addr, n_data,
                  t_dv, t_dn, t_dd, t_dt, t_done, div_q, div_tag_out,
                  t_we, t_wr_addr, t_wr_data, groups, tri_count, dn_t, rgb);

    -- ---- muxes: transform runs first, then tri_setup ----
    -- Each collector only sees divider results while its own block runs,
    -- so an idle collector can't write stale data.
    x_done    <= div_done when state = S_XFORM else '0';
    t_done    <= div_done when state = S_TRIS  else '0';
    g_addr    <= xg_addr when state = S_XFORM else tg_addr;
    div_valid <= x_dv    when state = S_XFORM else t_dv;
    div_numer <= x_dn    when state = S_XFORM else t_dn;
    div_denom <= x_dd    when state = S_XFORM else t_dd;
    div_tag   <= x_dt    when state = S_XFORM else t_dt;

    -- Vertex store read port: tri_setup during S_TRIS, line_renderer otherwise
    v_rd_mux  <= v_rd_ts when state = S_TRIS else lr_v_addr;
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
