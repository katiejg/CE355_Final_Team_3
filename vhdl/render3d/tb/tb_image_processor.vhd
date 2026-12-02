library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.render_pkg.all;
use work.tb_util.all;

--------------------------------------------------------------------------
-- tb_image_processor -- the whole system below the board-level wrappers
-- (no PLL, no D8M bridge, no HDMI transmitter), driven like a user would:
--
--   1. A fake camera writes one frame into the frame buffer through
--      video_store. Pixel at address p is the RGB888 colour that packs to
--      RGB686 '0' & p -- the same test pattern tb_render3d uses, so the
--      background can be checked against the C model.
--   2. For each point in points.hex: press the arrow keys until the cursor
--      is on it (8 px per press, from 320 240), then press place.
--      Points must be on the 8-px grid (points/blob8.txt is).
--   3. Press done -> point_list -> render3d builds the shape.
--   4. Play HDMI timing (as hdmi.vhd: 800 x 525 periods of 4 clocks) and
--      save displayed frames 0, SAVE_STEP, ... SAVE_LAST as
--      OUT_DIR/system_fNN.ppm (FRAMES_PER_STEP = 1, so frame NN is the C
--      model's frame NN).
--
-- No checking here: python3 sim/compare.py builds the expected picture
-- (C model object + camera pattern + cursor crosshair + point dots) and
-- compares. Debounce is shortened (DEBOUNCE_TICKS = 4) so presses are fast.
--------------------------------------------------------------------------
entity tb_image_processor is
    generic (
        DATA      : string   := "../vhdl/render3d/tb_data/blob8/";   -- inputs
        OUT_DIR   : string   := "out/blob8/";                         -- results
        SAVE_STEP : positive := 4;
        SAVE_LAST : natural  := 4
    );
end entity tb_image_processor;

architecture sim of tb_image_processor is
    constant H_TOTAL  : natural := 800;
    constant V_TOTAL  : natural := 525;
    constant PIX_DIV  : natural := 4;
    constant DEBOUNCE : natural := 4;
    constant HOLD     : natural := 4 * DEBOUNCE + 20;     -- clocks a key is held / released

    signal clock : std_logic := '0';
    signal reset : std_logic := '1';
    -- camera
    signal cam_clk, cam_vs, cam_de : std_logic := '0';
    signal cam_pixel  : std_logic_vector(23 downto 0) := (others => '0');
    signal cam_done   : boolean := false;
    -- user
    signal keys_n     : std_logic_vector(4 downto 0) := (others => '1');
    signal done_n     : std_logic := '1';
    -- display
    signal pixel_req, frame_sync : std_logic := '0';
    signal pixel      : std_logic_vector(23 downto 0);
    signal pixel_valid, missed : std_logic;

    type byte_file_t is file of character;

    -- RGB888 that video_store packs (pack686) to the 20-bit word '0' & p
    function cam_rgb(p : natural) return std_logic_vector is
        variable w : std_logic_vector(19 downto 0) := std_logic_vector(to_unsigned(p, 20));
    begin
        return w(19 downto 14) & "00" & w(13 downto 6) & w(5 downto 0) & "00";
    end function;
begin
    clock <= not clock after 5 ns;                       -- 100 MHz

    dut : entity work.image_processor
        generic map (DEBOUNCE_TICKS => DEBOUNCE, HOLD_DELAY_TICKS => 1_000_000,
                     REPEAT_TICKS => 1_000_000, FRAMES_PER_STEP => 1)
        port map (clock, reset, cam_clk, cam_vs, cam_de, cam_pixel, keys_n, done_n,
                  pixel_req, frame_sync, pixel, pixel_valid, missed);

    -- ---- fake camera: one 640 x 480 frame at 25 MHz, then idle ----
    cam_clk <= not cam_clk after 20 ns;
    camera : process
    begin
        wait until reset = '0';
        for k in 1 to 4 loop wait until rising_edge(cam_clk); end loop;
        cam_vs <= '1';                                   -- frame start (no pixel)
        wait until rising_edge(cam_clk);
        for p in 0 to SCREEN_W * SCREEN_H - 1 loop
            cam_de    <= '1';
            cam_pixel <= cam_rgb(p);
            wait until rising_edge(cam_clk);
        end loop;
        cam_de <= '0';
        cam_vs <= '0';
        for k in 1 to 4 loop wait until rising_edge(cam_clk); end loop;
        cam_done <= true;
        report "camera frame written";
        wait;
    end process;

    -- ---- HDMI timing, as in hdmi.vhd ----
    hdmi_timing : process
    begin
        wait until reset = '0';
        loop
            for v in 0 to V_TOTAL - 1 loop
                for h in 0 to H_TOTAL - 1 loop
                    if v < 480 then frame_sync <= '0'; else frame_sync <= '1'; end if;
                    if v < 480 and h < 640 then pixel_req <= '1'; end if;
                    wait until rising_edge(clock);
                    pixel_req <= '0';
                    for c in 1 to PIX_DIV - 1 loop wait until rising_edge(clock); end loop;
                end loop;
            end loop;
        end loop;
    end process;

    -- ---- user: place the points with the keys, press done, save frames ----
    user : process
        file f       : text;
        file img     : byte_file_t;
        variable l   : line;
        variable h8  : std_logic_vector(7 downto 0);
        variable h12a, h12b : std_logic_vector(11 downto 0);
        variable n   : natural;
        variable cx  : integer := SCREEN_W / 2;          -- where the cursor is
        variable cy  : integer := SCREEN_H / 2;
        variable tx, ty : integer;

        -- one press and release of an active-low key
        procedure press(signal k : out std_logic) is
        begin
            k <= '0';
            for c in 1 to HOLD loop wait until rising_edge(clock); end loop;
            k <= '1';
            for c in 1 to HOLD loop wait until rising_edge(clock); end loop;
        end procedure;

        procedure put(s : string) is
        begin
            for k in s'range loop write(img, s(k)); end loop;
        end procedure;

        -- Save the next displayed frame as OUT_DIR/image
        procedure save_frame(image : string) is
            variable px : unsigned(23 downto 0);
        begin
            file_open(img, OUT_DIR & image, write_mode);
            put("P6" & LF & "640 480" & LF & "255" & LF);
            wait until rising_edge(clock) and frame_sync = '0';
            for p in 0 to SCREEN_W * SCREEN_H - 1 loop
                wait until rising_edge(clock) and pixel_valid = '1';
                px := to_01(unsigned(pixel), '0');
                write(img, character'val(to_integer(px(23 downto 16))));
                write(img, character'val(to_integer(px(15 downto  8))));
                write(img, character'val(to_integer(px( 7 downto  0))));
            end loop;
            file_close(img);
            report "saved " & OUT_DIR & image;
        end procedure;
    begin
        wait for 50 ns;
        wait until rising_edge(clock);
        reset <= '0';
        wait until cam_done;

        -- place every point by walking the cursor there
        file_open(f, DATA & "points.hex", read_mode);
        next_line(f, l);  hex(l, h8);  n := to_integer(unsigned(h8));
        for k in 0 to n - 1 loop
            next_line(f, l);  hex(l, h12a);  hex(l, h12b);
            tx := to_integer(unsigned(h12a));
            ty := to_integer(unsigned(h12b));
            assert tx mod 8 = 0 and ty mod 8 = 0
                report "point (" & integer'image(tx) & ", " & integer'image(ty)
                       & ") is not on the 8-px cursor grid" severity failure;
            while cx < tx loop press(keys_n(2)); cx := cx + 8; end loop;   -- right
            while cx > tx loop press(keys_n(3)); cx := cx - 8; end loop;   -- left
            while cy < ty loop press(keys_n(0)); cy := cy + 8; end loop;   -- down
            while cy > ty loop press(keys_n(1)); cy := cy - 8; end loop;   -- up
            press(keys_n(4));                                              -- place
        end loop;
        file_close(f);
        report "placed " & integer'image(n) & " points with the keys";
        press(done_n);

        -- The object appears after the build and the next frame setup
        wait until rising_edge(clock) and << signal .tb_image_processor.dut.u_render3d.obj_en : std_logic >> = '1';
        for fr in 0 to SAVE_LAST loop
            wait until rising_edge(clock) and frame_sync = '1';
            if fr mod SAVE_STEP = 0 then
                if fr < 10 then save_frame("system_f0" & integer'image(fr) & ".ppm");
                else            save_frame("system_f"  & integer'image(fr) & ".ppm"); end if;
            else
                wait until rising_edge(clock) and frame_sync = '0';
            end if;
        end loop;

        if missed = '1' then
            report "a line ran out of time (missed = 1)" severity warning;
        else
            report "no line ran out of time (missed = 0)";
        end if;
        report "tb_image_processor: done, results in " & OUT_DIR;
        std.env.stop;
        wait;
    end process;
end architecture sim;
