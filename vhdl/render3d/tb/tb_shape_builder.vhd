library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.render_pkg.all;
use work.tb_util.all;

--------------------------------------------------------------------------
-- tb_shape_builder -- loads points.hex (input), builds the shape, and
-- WRITES the result in the C model's formats (no checking here):
--     OUT_DIR/grid.hex      grid parameters + grid RAM
--     OUT_DIR/normals.hex   normal RAM (all 2048 words)
-- Compare later, on any machine with the C dumps:  python3 sim/compare.py
--------------------------------------------------------------------------
entity tb_shape_builder is
    generic (
        DATA    : string := "../vhdl/render3d/tb_data/";     -- inputs
        OUT_DIR : string := "out/"                          -- results
    );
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
        variable h12a, h12b : std_logic_vector(11 downto 0);
        variable n         : natural := 0;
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

        -- ---- grid parameters + grid RAM -> grid.hex ----
        file_open(f, OUT_DIR & "grid.hex", write_mode);
        put_line(f, hx(std_logic_vector(x0), 4, true) & " " & hx(std_logic_vector(y0), 4, true) & " "
                  & hx(std_logic_vector(shift), 4) & " "
                  & hx(std_logic_vector(cx), 4, true) & " " & hx(std_logic_vector(cy), 4, true));
        for a in 0 to GRID * GRID - 1 loop
            g_addr <= to_unsigned(a, GRID_AW);
            wait until rising_edge(clock);              -- address latched
            wait for 1 ns;                              -- data out
            put_line(f, hx(g_data(24 downto 24), 1) & " " & hx(g_data(23 downto 0), 6, true));
        end loop;
        file_close(f);

        -- ---- normal RAM -> normals.hex (cells with i or j = 31 are never
        --      written; they show up as X and the compare skips them) ----
        file_open(f, OUT_DIR & "normals.hex", write_mode);
        for a in 0 to 2 ** NORM_AW - 1 loop
            n_addr <= to_unsigned(a, NORM_AW);
            wait until rising_edge(clock);
            wait for 1 ns;
            put_line(f, hx(n_data(35 downto 24), 3, true) & " " & hx(n_data(23 downto 12), 3, true)
                      & " " & hx(n_data(11 downto 0), 3, true));
        end loop;
        file_close(f);

        report "tb_shape_builder: done, results in " & OUT_DIR;
        std.env.stop;
        wait;
    end process;
end architecture sim;
