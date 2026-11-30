library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.pixel_pkg.all;
use work.render_pkg.all;
use work.tb_util.all;

--------------------------------------------------------------------------
-- tb_render3d -- the whole 3D design, end to end.
--
-- Loads points.hex, pulses build, then plays HDMI timing exactly like
-- hdmi.vhd (800 x 525 pixel periods of 4 clocks; pixel_req once per active
-- pixel; frame_sync high in vertical blanking). The "camera" returns a
-- pattern made from its read address, so its alignment is checked too.
--
-- The first displayed frame with the object is the C model's frame 0; with
-- FRAMES_PER_STEP = 1 the 5th is its frame 4. Each displayed pixel must be
-- the object colour where obj_fNN.hex says covered, else the camera
-- pattern for that pixel. Also reports `missed` (a line ran out of time).
-- Passes with "tb_render3d: PASS".  Long: ~10 M clocks.
--
-- Each checked frame is also saved as a binary PPM (P6), OUT_DIR/render3d_fNN.ppm,
-- so it can be viewed and diffed against the C model (sim/compare_frame.py).
-- Undefined ('X') pixel bits are saved as 0.
--------------------------------------------------------------------------
entity tb_render3d is
    generic (
        DATA       : string  := "../vhdl/render3d/tb_data/";
        OUT_DIR        : string  := "out/";
        CHECK_F04  : boolean := true
    );
end entity tb_render3d;

architecture sim of tb_render3d is
    constant H_TOTAL : natural := 800;
    constant V_TOTAL : natural := 525;
    constant PIX_DIV : natural := 4;

    signal clock : std_logic := '0';
    signal reset : std_logic := '1';
    signal pt_we, build : std_logic := '0';
    signal pt_addr  : unsigned(POINT_AW - 1 downto 0) := (others => '0');
    signal pt_x, pt_y : unsigned(9 downto 0) := (others => '0');
    signal pt_count : unsigned(5 downto 0) := (others => '0');
    signal pixel_req, frame_sync : std_logic := '0';
    signal cam_rd_addr : std_logic_vector(18 downto 0);
    signal cam_rd_data : std_logic_vector(19 downto 0);
    signal cam_addr_q  : std_logic_vector(18 downto 0) := (others => '0');
    signal pixel       : std_logic_vector(23 downto 0);
    signal pixel_valid, missed : std_logic;

    -- raw bytes for the PPM image
    type byte_file_t is file of character;

    -- camera pattern: a different RGB686 word per frame-buffer address
    function cam(addr : std_logic_vector(18 downto 0)) return std_logic_vector is
    begin
        return '0' & addr;
    end function;
begin
    clock <= not clock after 5 ns;

    dut : entity work.render3d
        generic map (FRAMES_PER_STEP => 1)
        port map (clock, reset, pt_we, pt_addr, pt_x, pt_y, pt_count, build,
                  '0', to_unsigned(0, 10), to_unsigned(0, 10),
                  pixel_req, frame_sync, cam_rd_addr, cam_rd_data, pixel, pixel_valid, missed);

    -- camera frame buffer model: 1-clock read latency, like bram.vhd
    process (clock)
    begin
        if rising_edge(clock) then
            cam_addr_q <= cam_rd_addr;
        end if;
    end process;
    cam_rd_data <= cam(cam_addr_q);

    -- ---- HDMI timing, as in hdmi.vhd ----
    process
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

    -- ---- stimulus and checking ----
    process
        file f       : text;
        variable l   : line;
        variable h4  : std_logic_vector(3 downto 0);
        variable h8  : std_logic_vector(7 downto 0);
        variable h12a, h12b : std_logic_vector(11 downto 0);
        variable h20 : std_logic_vector(19 downto 0);
        variable n, errors : natural := 0;
        variable expect : std_logic_vector(19 downto 0);

        file img : byte_file_t;

        procedure put(s : string) is
        begin
            for k in s'range loop write(img, s(k)); end loop;
        end procedure;

        procedure check_frame(name, image : string; variable errors : inout natural) is
            variable before : natural;
            variable px     : unsigned(23 downto 0);
        begin
            before := errors;
            file_open(f, DATA & name, read_mode);
            file_open(img, OUT_DIR & image, write_mode);
            put("P6" & LF & "640 480" & LF & "255" & LF);
            -- wait for the end of vertical blanking: the frame starts
            wait until rising_edge(clock) and frame_sync = '0';
            for p in 0 to SCREEN_W * SCREEN_H - 1 loop
                wait until rising_edge(clock) and pixel_valid = '1';
                px := to_01(unsigned(pixel), '0');
                write(img, character'val(to_integer(px(23 downto 16))));
                write(img, character'val(to_integer(px(15 downto  8))));
                write(img, character'val(to_integer(px( 7 downto  0))));
                next_line(f, l);  hex(l, h4);  hex(l, h20);
                if h4(0) = '1' then
                    expect := h20;                                     -- object
                else
                    expect := cam(std_logic_vector(to_unsigned(p, 19)));  -- camera
                end if;
                check(pixel = pack888(unpack686(expect)),
                      name & " pixel (" & integer'image(p mod SCREEN_W) & ", "
                      & integer'image(p / SCREEN_W) & ")", errors);
            end loop;
            file_close(f);
            file_close(img);
            report name & " checked: " & integer'image(errors - before)
                   & " mismatched pixels, image saved to " & OUT_DIR & image;
        end procedure;
    begin
        wait for 50 ns;
        wait until rising_edge(clock);
        reset <= '0';

        file_open(f, DATA & "points.hex", read_mode);
        next_line(f, l);  hex(l, h8);  n := to_integer(unsigned(h8));
        for k in 0 to MAX_POINTS - 1 loop
            next_line(f, l);  hex(l, h12a);  hex(l, h12b);
            pt_we <= '1';  pt_addr <= to_unsigned(k, POINT_AW);
            pt_x  <= unsigned(h12a(9 downto 0));  pt_y <= unsigned(h12b(9 downto 0));
            wait until rising_edge(clock);
        end loop;
        file_close(f);
        pt_we <= '0';  pt_count <= to_unsigned(n, 6);
        build <= '1';  wait until rising_edge(clock);  build <= '0';

        -- Skip frames until the object is on: render_ctrl shows it after the
        -- first setup, which happens in a vertical blanking interval.
        wait until rising_edge(clock) and << signal .tb_render3d.dut.obj_en : std_logic >> = '1';
        wait until rising_edge(clock) and frame_sync = '1';
        check_frame("obj_f00.hex", "render3d_f00.ppm", errors);
        if CHECK_F04 then
            for k in 1 to 3 loop                                 -- frames 1..3
                wait until rising_edge(clock) and frame_sync = '1';
                wait until rising_edge(clock) and frame_sync = '0';
            end loop;
            wait until rising_edge(clock) and frame_sync = '1';
            check_frame("obj_f04.hex", "render3d_f04.ppm", errors);
        end if;

        if missed = '1' then
            report "a line ran out of time (missed = 1)" severity warning;
        end if;
        if errors = 0 then
            report "tb_render3d: PASS";
        else
            report "tb_render3d: FAIL, " & integer'image(errors) & " mismatches" severity error;
        end if;
        std.env.stop;
        wait;
    end process;
end architecture sim;
