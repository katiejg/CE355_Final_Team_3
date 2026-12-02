library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- render3d -- top of the 3D design: placed points in, pixels out.
--
--   point list + build --> shape_builder --> frame_setup --> line_renderer
--                                                                |
--   camera frame buffer -----------------------------------> compositor --> hdmi
--
-- render_ctrl sequences the blocks; one div_pipe is shared between
-- shape_builder (while building) and frame_setup (every frame), and each
-- only sees divider results while it owns the divider.
-- Replaces `filters` on the read side of image_processor.
--
-- Play features (all 0 = the plain design, exactly as the C model):
--   color_sel (SW2-3) -- object colour, PALETTE index
--   puff_sel  (SW4-5) -- puffiness, PUFF_K index
--       both are latched when done is pressed, so each shape keeps its own
--       colour and puffiness; to change them, rebuild (press done again)
--   move_en   (SW6)   -- bob + breathe, live (see render_ctrl)
--------------------------------------------------------------------------
entity render3d is
    generic (
        FRAMES_PER_STEP : positive := 4
    );
    port (
        clock       : in  std_logic;
        reset       : in  std_logic;
        -- finished point list (Q14: produced outside this design)
        pt_we       : in  std_logic;
        pt_addr     : in  unsigned(POINT_AW - 1 downto 0);
        pt_x        : in  unsigned(9 downto 0);
        pt_y        : in  unsigned(9 downto 0);
        pt_count    : in  unsigned(5 downto 0);
        build       : in  std_logic;
        -- overlay while placing points (Q15)
        overlay_en  : in  std_logic;
        cursor_x    : in  unsigned(9 downto 0);
        cursor_y    : in  unsigned(9 downto 0);
        -- display
        pixel_req   : in  std_logic;
        frame_sync  : in  std_logic;
        cam_rd_addr : out std_logic_vector(18 downto 0);
        cam_rd_data : in  std_logic_vector(19 downto 0);
        pixel       : out std_logic_vector(23 downto 0);
        pixel_valid : out std_logic;
        -- debug
        missed      : out std_logic;
        -- play features (defaults: off)
        color_sel   : in  unsigned(1 downto 0) := "00";
        puff_sel    : in  unsigned(1 downto 0) := "00";
        move_en     : in  std_logic := '0'
    );
end entity render3d;

architecture rtl of render3d is
    -- control
    signal sb_start, sb_done, fs_start, fs_done, line0, obj_en, div_shape : std_logic;
    signal sb_busy : std_logic;
    signal ry      : unsigned(ANGLE_W - 1 downto 0);
    -- shape
    signal x0, y0, cx, cy : signed(COORD_W - 1 downto 0);
    signal shift          : unsigned(2 downto 0);
    signal g_addr, fs_g_addr : unsigned(GRID_AW - 1 downto 0);
    signal g_data         : std_logic_vector(GRID_DW - 1 downto 0);
    signal n_addr         : unsigned(NORM_AW - 1 downto 0);
    signal n_data         : std_logic_vector(NORM_DW - 1 downto 0);
    -- divider: one per user, then the shared unit
    signal sb_dv, fs_dv, dv, dd_out, sb_done_div, fs_done_div : std_logic;
    signal sb_dn, fs_dn, dn, dq : signed(DIV_NUMER_W - 1 downto 0);
    signal sb_dd, fs_dd, dd     : signed(DIV_DENOM_W - 1 downto 0);
    signal sb_dt, fs_dt, dt, dt_out : std_logic_vector(DIV_TAG_W - 1 downto 0);
    -- frame -> line renderer
    signal lr_v_addr : unsigned(VERT_AW - 1 downto 0);
    signal lr_v_data : std_logic_vector(VERT_DW - 1 downto 0);
    signal lr_t_addr : unsigned(TRI_AW - 1 downto 0);
    signal lr_t_data : std_logic_vector(TRI_DW - 1 downto 0);
    signal groups    : group_array_t;
    signal tri_count : unsigned(TRI_AW - 1 downto 0);
    -- line renderer <-> compositor
    signal ls_comp, ls_any : std_logic;
    signal ly_comp, ly_any : unsigned(8 downto 0);
    signal disp_sel, disp_rd, disp_cov : std_logic;
    signal disp_x     : unsigned(9 downto 0);
    signal disp_color : std_logic_vector(19 downto 0);
    signal lr_busy    : std_logic;
    -- points for the overlay
    signal points     : point_array_t;
    -- per-shape colour and puffiness (latched on build), movement offsets
    signal shape_rgb  : std_logic_vector(23 downto 0);
    signal shape_k    : unsigned(3 downto 0);
    signal bob        : signed(BOB_W - 1 downto 0);
    signal breathe    : signed(BREATHE_W - 1 downto 0);
    -- dots are hidden from a build until the next point is placed
    signal dots_hidden : std_logic;
    signal dot_count   : unsigned(5 downto 0);
begin

    u_ctrl : entity work.render_ctrl
        generic map (FRAMES_PER_STEP)
        port map (clock, reset, build, frame_sync, sb_start, sb_done, fs_start, fs_done,
                  line0, ry, obj_en, div_shape, move_en, bob, breathe);

    u_shape : entity work.shape_builder
        port map (clock, reset, pt_we, pt_addr, pt_x, pt_y, pt_count, sb_start,
                  sb_busy, sb_done, x0, y0, cx, cy, shift,
                  fs_g_addr, g_data, n_addr, n_data,
                  sb_dv, sb_dn, sb_dd, sb_dt, sb_done_div, dq, dt_out, shape_k);

    u_frame : entity work.frame_setup
        port map (clock, reset, fs_start, ry, to_unsigned(TILT, ANGLE_W), fs_done,
                  x0, y0, cx, cy, shift, fs_g_addr, g_data, n_addr, n_data,
                  fs_dv, fs_dn, fs_dd, fs_dt, fs_done_div, dq, dt_out,
                  lr_v_addr, lr_v_data, lr_t_addr, lr_t_data, groups, tri_count,
                  shape_rgb, bob, breathe);

    -- ---- shared divider ----
    dv <= sb_dv when div_shape = '1' else fs_dv;
    dn <= sb_dn when div_shape = '1' else fs_dn;
    dd <= sb_dd when div_shape = '1' else fs_dd;
    dt <= sb_dt when div_shape = '1' else fs_dt;
    sb_done_div <= dd_out when div_shape = '1' else '0';
    fs_done_div <= dd_out when div_shape = '0' else '0';
    u_div : entity work.div_pipe
        port map (clock, reset, dv, dn, dd, dt, dd_out, dq, dt_out);

    -- ---- line renderer: line 0 from render_ctrl, the rest from the compositor ----
    ls_any <= line0 or ls_comp;
    ly_any <= (others => '0') when line0 = '1' else ly_comp;
    u_lines : entity work.line_renderer
        port map (clock, reset, obj_en, ls_any, ly_any, lr_busy, missed,
                  groups, lr_t_addr, lr_t_data, lr_v_addr, lr_v_data,
                  disp_sel, disp_rd, disp_x, disp_cov, disp_color);

    u_comp : entity work.compositor
        port map (clock, reset, pixel_req, frame_sync, obj_en, overlay_en, cursor_x, cursor_y,
                  points, dot_count, cam_rd_addr, cam_rd_data,
                  disp_sel, disp_rd, disp_x, disp_cov, disp_color, ls_comp, ly_comp,
                  pixel, pixel_valid);

    -- ---- colour and puffiness for this shape: read the switches on done ----
    shape_process : process (clock, reset)
    begin
        if (reset = '1') then
            shape_rgb <= PALETTE(0);
            shape_k   <= to_unsigned(PUFF_K(0), 4);
        elsif (rising_edge(clock)) then
            if (build = '1') then
                shape_rgb <= PALETTE(to_integer(color_sel));
                shape_k   <= to_unsigned(PUFF_K(to_integer(puff_sel)), 4);
            end if;
        end if;
    end process shape_process;

    -- ---- placed-point dots: hidden once the shape is built ----
    -- A build hides them; the next placed point (which starts a new list,
    -- see point_list) shows them again.
    dots_process : process (clock, reset)
    begin
        if (reset = '1') then
            dots_hidden <= '0';
        elsif (rising_edge(clock)) then
            if (build = '1') then
                dots_hidden <= '1';
            elsif (pt_we = '1') then
                dots_hidden <= '0';
            end if;
        end if;
    end process dots_process;
    dot_count <= (others => '0') when dots_hidden = '1' else pt_count;

    -- ---- copy of the point list for the overlay (all 32 compared per pixel) ----
    process (clock)
    begin
        if rising_edge(clock) then
            if pt_we = '1' then
                points(to_integer(pt_addr)) <= (pt_x, pt_y);
            end if;
        end if;
    end process;

end architecture rtl;
