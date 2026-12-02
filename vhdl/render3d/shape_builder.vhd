library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- shape_builder -- once per shape: point list -> outline -> height grid
-- -> normals.  C reference: vertex_buffer.c, stroke.c, inflate.c, normals.c.
--
-- Owns the shape's RAMs (point list, outline, distance, grid, normals) and
-- the square-root unit. The grid and normal RAMs have read ports for
-- frame_setup; the control FSM only lets frame_setup read them when no
-- build is running.
--
-- FSM (two-process):  S_IDLE --build--> S_STROKE -> S_MASK -> S_HEIGHT
--       -> S_NORMALS -> S_IDLE (done)
--------------------------------------------------------------------------
entity shape_builder is
    port (
        clock       : in  std_logic;
        reset       : in  std_logic;
        -- point list in (Q14: the finished list comes from outside)
        pt_we       : in  std_logic;
        pt_addr     : in  unsigned(POINT_AW - 1 downto 0);
        pt_x        : in  unsigned(9 downto 0);
        pt_y        : in  unsigned(9 downto 0);
        pt_count    : in  unsigned(5 downto 0);
        build       : in  std_logic;                          -- start a build
        busy        : out std_logic;
        done        : out std_logic;                          -- 1-clock pulse
        -- grid parameters
        x0, y0      : out signed(COORD_W - 1 downto 0);
        cx, cy      : out signed(COORD_W - 1 downto 0);
        shift       : out unsigned(2 downto 0);
        -- read ports for frame_setup (1-clock latency)
        g_rd_addr   : in  unsigned(GRID_AW - 1 downto 0);
        g_rd_data   : out std_logic_vector(GRID_DW - 1 downto 0);
        n_rd_addr   : in  unsigned(NORM_AW - 1 downto 0);
        n_rd_data   : out std_logic_vector(NORM_DW - 1 downto 0);
        -- shared divider (used by normals_gen during a build)
        div_valid   : out std_logic;
        div_numer   : out signed(DIV_NUMER_W - 1 downto 0);
        div_denom   : out signed(DIV_DENOM_W - 1 downto 0);
        div_tag     : out std_logic_vector(DIV_TAG_W - 1 downto 0);
        div_done    : in  std_logic;
        div_q       : in  signed(DIV_NUMER_W - 1 downto 0);
        div_tag_out : in  std_logic_vector(DIV_TAG_W - 1 downto 0);
        -- puffiness for this build (render3d holds it from the done press)
        puff_k      : in  unsigned(3 downto 0) := to_unsigned(INFLATE_K, 4)
    );
end entity shape_builder;

architecture rtl of shape_builder is
    type state_t is (S_IDLE, S_STROKE, S_MASK, S_HEIGHT, S_NORMALS);
    signal state, state_c : state_t;
    -- start pulses to each stage, and done
    signal go_stroke, go_stroke_c, go_mask, go_mask_c   : std_logic;
    signal go_height, go_height_c, go_normals, go_normals_c : std_logic;
    signal done_r, done_c : std_logic;
    signal dn_stroke, dn_mask, dn_height, dn_normals : std_logic;
    signal count_r, count_c : unsigned(5 downto 0);

    -- point RAM
    signal pt_rd_addr : unsigned(POINT_AW - 1 downto 0);
    signal pt_rd_data : std_logic_vector(POINT_DW - 1 downto 0);
    -- outline RAM
    signal ol_we      : std_logic;
    signal ol_wr_addr, ol_rd_addr : unsigned(OUTLINE_AW - 1 downto 0);
    signal ol_wr_data, ol_rd_data : std_logic_vector(OUTLINE_DW - 1 downto 0);
    signal ol_count   : unsigned(OUTLINE_AW downto 0);
    -- distance RAM (written by mask, then read/written by height)
    signal dm_we, dh_we, d_we : std_logic;
    signal dm_addr, dh_wr_addr, d_wr_addr, d_rd_addr : unsigned(GRID_AW - 1 downto 0);
    signal dm_data, dh_wr_data, d_wr_data : unsigned(DIST_W - 1 downto 0);
    signal d_wr_slv, d_rd_slv : std_logic_vector(DIST_W - 1 downto 0);
    -- grid RAM
    signal g_we       : std_logic;
    signal g_wr_addr, g_addr_ng, g_rd_mux : unsigned(GRID_AW - 1 downto 0);
    signal g_wr_data, g_rd_int : std_logic_vector(GRID_DW - 1 downto 0);
    -- normal RAM
    signal n_we       : std_logic;
    signal n_wr_addr  : unsigned(NORM_AW - 1 downto 0);
    signal n_wr_data  : std_logic_vector(NORM_DW - 1 downto 0);
    -- square root, shared by inflate_height and normals_gen
    signal sqh_valid, sqn_valid, sq_valid, sq_done : std_logic;
    signal sqh_rad, sqn_rad, sq_rad : unsigned(SQRT_IN_W - 1 downto 0);
    signal sq_root : unsigned(SQRT_OUT_W - 1 downto 0);
    -- grid parameters
    signal x0_s, y0_s, cx_s, cy_s : signed(COORD_W - 1 downto 0);
    signal shift_s : unsigned(2 downto 0);
begin

    -- ---- control ----
    clocked_process : process (clock, reset)
    begin
        if (reset = '1') then
            state      <= S_IDLE;
            count_r    <= (others => '0');
            go_stroke  <= '0';
            go_mask    <= '0';
            go_height  <= '0';
            go_normals <= '0';
            done_r     <= '0';
        elsif (rising_edge(clock)) then
            state      <= state_c;
            count_r    <= count_c;
            go_stroke  <= go_stroke_c;
            go_mask    <= go_mask_c;
            go_height  <= go_height_c;
            go_normals <= go_normals_c;
            done_r     <= done_c;
        end if;
    end process clocked_process;

    fsm_process : process (pt_count, build, state, dn_stroke, dn_mask, dn_height,
                           dn_normals, count_r)
    begin
        -- defaults: hold every register, no pulses
        state_c      <= state;
        count_c      <= count_r;
        go_stroke_c  <= '0';
        go_mask_c    <= '0';
        go_height_c  <= '0';
        go_normals_c <= '0';
        done_c       <= '0';

        case state is
            when S_IDLE =>
                if (build = '1') then
                    count_c     <= pt_count;
                    go_stroke_c <= '1';
                    state_c     <= S_STROKE;
                end if;

            when S_STROKE =>
                if (dn_stroke = '1') then
                    go_mask_c <= '1';
                    state_c   <= S_MASK;
                end if;

            when S_MASK =>
                if (dn_mask = '1') then
                    go_height_c <= '1';
                    state_c     <= S_HEIGHT;
                end if;

            when S_HEIGHT =>
                if (dn_height = '1') then
                    go_normals_c <= '1';
                    state_c      <= S_NORMALS;
                end if;

            when S_NORMALS =>
                if (dn_normals = '1') then
                    done_c  <= '1';
                    state_c <= S_IDLE;
                end if;

            when OTHERS =>
                state_c <= S_IDLE;
        end case;
    end process fsm_process;

    done <= done_r;
    busy <= '0' when state = S_IDLE else '1';

    -- ---- stages ----
    u_stroke : entity work.stroke
        port map (clock, reset, go_stroke, count_r, pt_rd_addr, pt_rd_data,
                  ol_we, ol_wr_addr, ol_wr_data, ol_count, dn_stroke);

    u_mask : entity work.inflate_mask
        port map (clock, reset, go_mask, ol_count, ol_rd_addr, ol_rd_data,
                  x0_s, y0_s, cx_s, cy_s, shift_s, dm_we, dm_addr, dm_data, dn_mask);

    u_height : entity work.inflate_height
        port map (clock, reset, go_height, shift_s, d_rd_addr, unsigned(d_rd_slv),
                  dh_we, dh_wr_addr, dh_wr_data, sqh_valid, sqh_rad, sq_done, sq_root,
                  g_we, g_wr_addr, g_wr_data, dn_height, puff_k);

    u_normals : entity work.normals_gen
        port map (clock, reset, go_normals, x0_s, y0_s, cx_s, cy_s, shift_s,
                  g_addr_ng, g_rd_int, sqn_valid, sqn_rad, sq_done, sq_root,
                  div_valid, div_numer, div_denom, div_tag, div_done, div_q, div_tag_out,
                  n_we, n_wr_addr, n_wr_data, dn_normals);

    -- ---- square root: heights first, then normals (never both) ----
    sq_valid <= sqh_valid when state = S_HEIGHT else sqn_valid;
    sq_rad   <= sqh_rad   when state = S_HEIGHT else sqn_rad;
    u_sqrt : entity work.sqrt_pipe
        port map (clock, reset, sq_valid, sq_rad, sq_done, sq_root);

    -- ---- RAMs ----
    u_pt_ram : entity work.bram
        generic map (MAX_POINTS, POINT_AW, POINT_DW)
        port map (clock, std_logic_vector(pt_rd_addr), std_logic_vector(pt_addr), pt_we,
                  pt_rd_data, std_logic_vector(pt_x) & std_logic_vector(pt_y));

    u_ol_ram : entity work.bram
        generic map (MAX_OUTLINE, OUTLINE_AW, OUTLINE_DW)
        port map (clock, std_logic_vector(ol_rd_addr), std_logic_vector(ol_wr_addr), ol_we,
                  ol_rd_data, ol_wr_data);

    d_we      <= dm_we      when state = S_MASK else dh_we;
    d_wr_addr <= dm_addr    when state = S_MASK else dh_wr_addr;
    d_wr_data <= dm_data    when state = S_MASK else dh_wr_data;
    d_wr_slv  <= std_logic_vector(d_wr_data);
    u_d_ram : entity work.bram
        generic map (GRID * GRID, GRID_AW, DIST_W)
        port map (clock, std_logic_vector(d_rd_addr), std_logic_vector(d_wr_addr), d_we,
                  d_rd_slv, d_wr_slv);

    -- Grid read port: normals_gen during S_NORMALS, frame_setup otherwise
    g_rd_mux  <= g_addr_ng when state = S_NORMALS else g_rd_addr;
    u_g_ram : entity work.bram
        generic map (GRID * GRID, GRID_AW, GRID_DW)
        port map (clock, std_logic_vector(g_rd_mux), std_logic_vector(g_wr_addr), g_we,
                  g_rd_int, g_wr_data);
    g_rd_data <= g_rd_int;

    u_n_ram : entity work.bram
        generic map (2 ** NORM_AW, NORM_AW, NORM_DW)
        port map (clock, std_logic_vector(n_rd_addr), std_logic_vector(n_wr_addr), n_we,
                  n_rd_data, n_wr_data);

    x0 <= x0_s;  y0 <= y0_s;  cx <= cx_s;  cy <= cy_s;  shift <= shift_s;

end architecture rtl;
