library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.render_pkg.all;
use work.tb_util.all;

--------------------------------------------------------------------------
-- tb_shape_builder -- loads points.hex, builds the shape, and compares the
-- grid parameters, grid RAM and normal RAM with grid.hex and normals.hex.
-- Passes if it ends with "tb_shape_builder: PASS".
--------------------------------------------------------------------------
entity tb_shape_builder is
    generic (DATA : string := "../vhdl/render3d/tb_data/");
end entity tb_shape_builder;

architecture sim of tb_shape_builder is
    signal clock : std_logic := '0';
    signal reset : std_logic := '1';
    signal pt_we, build, busy, done : std_logic := '0';
    signal pt_addr  : unsigned(POINT_AW - 1 downto 0) := (others => '0');
    signal pt_x, pt_y : unsigned(9 downto 0) := (others => '0');
    signal pt_count : unsigned(5 downto 0) := (others => '0');
    signal x0, y0, cx, cy : signed(COORD_W - 1 downto 0);
    signal shift    : unsigned(2 downto 0);
    signal g_addr   : unsigned(GRID_AW - 1 downto 0) := (others => '0');
    signal g_data   : std_logic_vector(GRID_DW - 1 downto 0);
    signal n_addr   : unsigned(NORM_AW - 1 downto 0) := (others => '0');
    signal n_data   : std_logic_vector(NORM_DW - 1 downto 0);
    signal dv, dd_out : std_logic;
    signal dn, dq   : signed(DIV_NUMER_W - 1 downto 0);
    signal dd       : signed(DIV_DENOM_W - 1 downto 0);
    signal dt, dt_out : std_logic_vector(DIV_TAG_W - 1 downto 0);
begin
    clock <= not clock after 5 ns;                          -- 100 MHz

    dut : entity work.shape_builder
        port map (clock, reset, pt_we, pt_addr, pt_x, pt_y, pt_count, build, busy, done,
                  x0, y0, cx, cy, shift, g_addr, g_data, n_addr, n_data,
                  dv, dn, dd, dt, dd_out, dq, dt_out);

    u_div : entity work.div_pipe port map (clock, reset, dv, dn, dd, dt, dd_out, dq, dt_out);

    process
        file f      : text;
        variable l  : line;
        variable h4 : std_logic_vector(3 downto 0);
        variable h8 : std_logic_vector(7 downto 0);
        variable h12a, h12b, h12c : std_logic_vector(11 downto 0);
        variable h16 : std_logic_vector(15 downto 0);
        variable h24 : std_logic_vector(23 downto 0);
        variable n, errors : natural := 0;
        variable cycles    : natural := 0;
    begin
        wait for 50 ns;
        wait until rising_edge(clock);
        reset <= '0';

        -- ---- load the point list ----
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

        -- ---- build ----
        while done /= '1' loop
            wait until rising_edge(clock);
            cycles := cycles + 1;
            assert cycles < 5_000_000 report "timeout waiting for done" severity failure;
        end loop;
        report "shape built in " & integer'image(cycles) & " clocks";

        -- ---- grid parameters ----
        file_open(f, DATA & "grid.hex", read_mode);
        next_line(f, l);
        hex(l, h16);  check(resize(x0, 16) = signed(h16), "x0", errors);
        hex(l, h16);  check(resize(y0, 16) = signed(h16), "y0", errors);
        hex(l, h16);  check(resize(shift, 16) = unsigned(h16), "shift", errors);
        hex(l, h16);  check(resize(cx, 16) = signed(h16), "cx", errors);
        hex(l, h16);  check(resize(cy, 16) = signed(h16), "cy", errors);

        -- ---- grid RAM ----
        for a in 0 to GRID * GRID - 1 loop
            next_line(f, l);  hex(l, h4);  hex(l, h24);
            g_addr <= to_unsigned(a, GRID_AW);
            wait until rising_edge(clock);              -- address latched
            wait for 1 ns;                              -- data out
            check(g_data(24) = h4(0) and g_data(23 downto 0) = h24,
                  "grid[" & integer'image(a) & "]", errors);
        end loop;
        file_close(f);

        -- ---- normal RAM (cells i, j <= 30 only; the rest is never written) ----
        file_open(f, DATA & "normals.hex", read_mode);
        for a in 0 to 2 ** NORM_AW - 1 loop
            next_line(f, l);  hex(l, h12a);  hex(l, h12b);  hex(l, h12c);
            if a / 64 <= GRID - 2 and (a mod 64) / 2 <= GRID - 2 then
                n_addr <= to_unsigned(a, NORM_AW);
                wait until rising_edge(clock);
                wait for 1 ns;
                check(n_data = h12a & h12b & h12c, "normal[" & integer'image(a) & "]", errors);
            end if;
        end loop;
        file_close(f);

        if errors = 0 then
            report "tb_shape_builder: PASS";
        else
            report "tb_shape_builder: FAIL, " & integer'image(errors) & " mismatches" severity error;
        end if;
        std.env.stop;
        wait;
    end process;
end architecture sim;
