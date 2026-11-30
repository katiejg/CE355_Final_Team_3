library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.render_pkg.all;
use work.tb_util.all;

--------------------------------------------------------------------------
-- tb_frame_setup -- feeds frame_setup the C model's grid and normals
-- (inputs: grid.hex, normals.hex), runs one frame at angle
-- FRAME * SPIN_STEP, and WRITES the results in the C model's formats (no
-- checking here):
--     OUT_DIR/verts_fNN.hex    vertex store
--     OUT_DIR/tris_fNN.hex     triangle count + entries
--     OUT_DIR/groups_fNN.hex   group boxes
-- FRAME = 0 (unrotated) or 4 (45 degrees).
-- Compare later, on any machine with the C dumps:  python3 sim/compare.py
--------------------------------------------------------------------------
entity tb_frame_setup is
    generic (
        DATA    : string  := "../vhdl/render3d/tb_data/";   -- inputs
        OUT_DIR : string  := "out/";                        -- results
        FRAME   : natural := 0
    );
end entity tb_frame_setup;

architecture sim of tb_frame_setup is
    function fname(base : string) return string is
    begin
        if FRAME < 10 then return OUT_DIR & base & "_f0" & integer'image(FRAME) & ".hex";
        else return OUT_DIR & base & "_f" & integer'image(FRAME) & ".hex"; end if;
    end function;

    signal clock : std_logic := '0';
    signal reset : std_logic := '1';
    signal start, done : std_logic := '0';
    signal x0, y0, cx, cy : signed(COORD_W - 1 downto 0) := (others => '0');
    signal shift  : unsigned(2 downto 0) := (others => '0');
    signal g_addr : unsigned(GRID_AW - 1 downto 0);
    signal g_data : std_logic_vector(GRID_DW - 1 downto 0);
    signal n_addr : unsigned(NORM_AW - 1 downto 0);
    signal n_data : std_logic_vector(NORM_DW - 1 downto 0);
    signal dv, dd_out : std_logic;
    signal dn, dq : signed(DIV_NUMER_W - 1 downto 0);
    signal dd     : signed(DIV_DENOM_W - 1 downto 0);
    signal dt, dt_out : std_logic_vector(DIV_TAG_W - 1 downto 0);
    signal v_addr : unsigned(VERT_AW - 1 downto 0) := (others => '0');
    signal v_data : std_logic_vector(VERT_DW - 1 downto 0);
    signal t_addr : unsigned(TRI_AW - 1 downto 0) := (others => '0');
    signal t_data : std_logic_vector(TRI_DW - 1 downto 0);
    signal groups : group_array_t;
    signal tri_count : unsigned(TRI_AW - 1 downto 0);

    -- RAM models for shape_builder's grid and normal RAMs
    type grid_mem_t is array (0 to GRID * GRID - 1) of std_logic_vector(GRID_DW - 1 downto 0);
    type norm_mem_t is array (0 to 2 ** NORM_AW - 1) of std_logic_vector(NORM_DW - 1 downto 0);
    signal grid_mem : grid_mem_t;
    signal norm_mem : norm_mem_t;
    signal loaded   : boolean := false;
begin
    clock <= not clock after 5 ns;

    dut : entity work.frame_setup
        port map (clock, reset, start, to_unsigned(FRAME * SPIN_STEP, ANGLE_W),
                  to_unsigned(TILT, ANGLE_W), done, x0, y0, cx, cy, shift,
                  g_addr, g_data, n_addr, n_data, dv, dn, dd, dt, dd_out, dq, dt_out,
                  v_addr, v_data, t_addr, t_data, groups, tri_count);

    u_div : entity work.div_pipe port map (clock, reset, dv, dn, dd, dt, dd_out, dq, dt_out);

    -- 1-clock-latency reads, like bram.vhd
    process (clock)
    begin
        if rising_edge(clock) then
            g_data <= grid_mem(to_integer(g_addr));
            n_data <= norm_mem(to_integer(n_addr));
        end if;
    end process;

    process
        file f      : text;
        variable l  : line;
        variable h4 : std_logic_vector(3 downto 0);
        variable h12a, h12b, h12c : std_logic_vector(11 downto 0);
        variable h16a : std_logic_vector(15 downto 0);
        variable h24 : std_logic_vector(23 downto 0);
        variable v   : vert_t;
        variable t   : tri_t;
        variable cnt, cycles : natural := 0;
    begin
        -- ---- load the shape the C model built ----
        file_open(f, DATA & "grid.hex", read_mode);
        next_line(f, l);
        hex(l, h16a);  x0 <= resize(signed(h16a), COORD_W);
        hex(l, h16a);  y0 <= resize(signed(h16a), COORD_W);
        hex(l, h16a);  shift <= unsigned(h16a(2 downto 0));
        hex(l, h16a);  cx <= resize(signed(h16a), COORD_W);
        hex(l, h16a);  cy <= resize(signed(h16a), COORD_W);
        for a in 0 to GRID * GRID - 1 loop
            next_line(f, l);  hex(l, h4);  hex(l, h24);
            grid_mem(a) <= h4(0) & h24;
        end loop;
        file_close(f);
        file_open(f, DATA & "normals.hex", read_mode);
        for a in 0 to 2 ** NORM_AW - 1 loop
            next_line(f, l);  hex(l, h12a);  hex(l, h12b);  hex(l, h12c);
            norm_mem(a) <= h12a & h12b & h12c;
        end loop;
        file_close(f);

        wait for 50 ns;
        wait until rising_edge(clock);
        reset <= '0';
        wait until rising_edge(clock);
        start <= '1';  wait until rising_edge(clock);  start <= '0';
        while done /= '1' loop
            wait until rising_edge(clock);
            cycles := cycles + 1;
            assert cycles < 1_000_000 report "timeout waiting for done" severity failure;
        end loop;
        report "frame setup took " & integer'image(cycles) & " clocks (vblank budget 144000)";

        -- ---- vertex store -> verts_fNN.hex ----
        file_open(f, fname("verts"), write_mode);
        for a in 0 to 2 ** VERT_AW - 1 loop
            v_addr <= to_unsigned(a, VERT_AW);
            wait until rising_edge(clock);
            wait for 1 ns;
            v := unpack_vert(v_data);
            put_line(f, hx(std_logic_vector'(0 => v.valid), 1) & " " & hx(std_logic_vector(v.sx), 3, true) & " "
                      & hx(std_logic_vector(v.sy), 3, true) & " " & hx(std_logic_vector(v.z), 7, true));
        end loop;
        file_close(f);

        -- ---- triangle RAM -> tris_fNN.hex ----
        cnt := to_integer(tri_count);
        file_open(f, fname("tris"), write_mode);
        put_line(f, hx(std_logic_vector(tri_count), 4));
        for a in 0 to cnt - 1 loop
            t_addr <= to_unsigned(a, TRI_AW);
            wait until rising_edge(clock);
            wait for 1 ns;
            t := unpack_tri(t_data);
            put_line(f, hx(std_logic_vector(t.ymin), 3) & " " & hx(std_logic_vector(t.ymax), 3) & " "
                      & hx(std_logic_vector(t.id), 4) & " " & hx(std_logic_vector(t.dzdx), 8, true) & " "
                      & hx(std_logic_vector(t.dzdy), 8, true) & " " & hx(t.color, 5));
        end loop;
        file_close(f);

        -- ---- group boxes -> groups_fNN.hex ----
        file_open(f, fname("groups"), write_mode);
        for g in 0 to NGROUPS - 1 loop
            put_line(f, hx(std_logic_vector(groups(g).ymin), 4, true) & " "
                      & hx(std_logic_vector(groups(g).ymax), 4, true) & " "
                      & hx(std_logic_vector(groups(g).first), 4) & " "
                      & hx(std_logic_vector(groups(g).count), 4));
        end loop;
        file_close(f);

        report "tb_frame_setup: done (frame " & integer'image(FRAME) & "), results in " & OUT_DIR;
        std.env.stop;
        wait;
    end process;
end architecture sim;
