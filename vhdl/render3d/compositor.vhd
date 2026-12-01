library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pixel_pkg.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- compositor -- chooses each displayed pixel (Q1, Q15):
--     cursor crosshair > placed point > 3D object > camera
--
-- Same handshake as filters in overlay.vhd: on pixel_req the current
-- addresses go to the frame buffer (camera) and the line buffer (object);
-- their data is back one clock later and the chosen pixel is registered,
-- well inside the 4-clock pixel period. frame_sync resets the position.
--
-- At the first pixel of display line y it asks line_renderer to start
-- drawing line y + 1 (line 0 is drawn during vertical blanking by
-- render_ctrl). The line buffer shown is y mod 2.
--------------------------------------------------------------------------
entity compositor is
    port (
        clock       : in  std_logic;
        reset       : in  std_logic;
        pixel_req   : in  std_logic;
        frame_sync  : in  std_logic;
        obj_en      : in  std_logic;
        overlay_en  : in  std_logic;
        cursor_x    : in  unsigned(9 downto 0);
        cursor_y    : in  unsigned(9 downto 0);
        points      : in  point_array_t;
        pt_count    : in  unsigned(5 downto 0);
        -- camera frame buffer (1-clock read latency)
        cam_rd_addr : out std_logic_vector(18 downto 0);
        cam_rd_data : in  std_logic_vector(19 downto 0);
        -- line_renderer
        disp_sel    : out std_logic;
        disp_rd     : out std_logic;
        disp_x      : out unsigned(9 downto 0);
        disp_cov    : in  std_logic;
        disp_color  : in  std_logic_vector(19 downto 0);
        line_start  : out std_logic;
        line_y      : out unsigned(8 downto 0);
        -- to hdmi
        pixel       : out std_logic_vector(23 downto 0);
        pixel_valid : out std_logic
    );
end entity compositor;

architecture rtl of compositor is
    -- Crosshair size from Katie's overlay design: arms 10 px, 3 px thick
    constant CROSS_ARM  : integer := 10;                     -- half-length, px
    constant CROSS_HALF : integer := 1;                      -- half-thickness, px
    signal x, x_d   : unsigned(9 downto 0);
    signal y, y_d   : unsigned(8 downto 0);
    signal cam_cnt  : unsigned(18 downto 0);
    signal req_d    : std_logic;

    function near(a, b : unsigned; r : integer) return boolean is
        variable d : integer;
    begin
        d := to_integer(a) - to_integer(b);
        return d >= -r and d <= r;
    end function;
begin

    cam_rd_addr <= std_logic_vector(cam_cnt);
    disp_x      <= x;
    disp_rd     <= pixel_req;
    disp_sel    <= y(0);

    -- ---- position, like filters' address counter ----
    process (clock)
    begin
        if rising_edge(clock) then
            line_start <= '0';
            req_d      <= pixel_req;
            x_d        <= x;
            y_d        <= y;
            if reset = '1' or frame_sync = '1' then
                x <= (others => '0');  y <= (others => '0');  cam_cnt <= (others => '0');
            elsif pixel_req = '1' then
                if x = 0 and y < SCREEN_H - 1 then             -- start drawing the next line
                    line_start <= '1';
                    line_y     <= y + 1;
                end if;
                -- Wrap after the last pixel (like Lab 5's filters), so the
                -- frame buffer is never read past its end while waiting
                -- for frame_sync.
                if cam_cnt = SCREEN_W * SCREEN_H - 1 then
                    cam_cnt <= (others => '0');
                else
                    cam_cnt <= cam_cnt + 1;
                end if;
                if x = SCREEN_W - 1 then
                    x <= (others => '0');
                    y <= y + 1;
                else
                    x <= x + 1;
                end if;
            end if;
        end if;
    end process;

    -- ---- choose the pixel (data for x_d, y_d is valid while req_d = '1') ----
    process (clock)
        variable on_point : boolean;
        variable c888     : std_logic_vector(23 downto 0);
    begin
        if rising_edge(clock) then
            pixel_valid <= req_d;
            if req_d = '1' then
                on_point := false;
                for k in 0 to MAX_POINTS - 1 loop
                    if k < to_integer(pt_count) and near(x_d, points(k).x, 1)
                       and near(resize(y_d, 10), points(k).y, 1) then
                        on_point := true;
                    end if;
                end loop;

                if overlay_en = '1' and
                   ((near(resize(y_d, 10), cursor_y, CROSS_HALF) and near(x_d, cursor_x, CROSS_ARM)) or
                    (near(x_d, cursor_x, CROSS_HALF) and near(resize(y_d, 10), cursor_y, CROSS_ARM))) then
                    c888 := CURSOR_COLOR;
                elsif overlay_en = '1' and on_point then
                    c888 := POINT_COLOR;
                elsif obj_en = '1' and disp_cov = '1' then
                    c888 := pack888(unpack686(disp_color));
                else
                    c888 := pack888(unpack686(cam_rd_data));
                end if;
                pixel <= c888;
            end if;
        end if;
    end process;

end architecture rtl;
