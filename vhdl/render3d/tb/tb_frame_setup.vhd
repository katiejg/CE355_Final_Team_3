library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.render_pkg.all;
use work.tb_util.all;

--------------------------------------------------------------------------
-- tb_frame_setup -- feeds frame_setup the C model's grid and normals
-- (grid.hex, normals.hex), runs one frame at angle FRAME * SPIN_STEP, and
-- compares the vertex store, triangle RAM and group boxes with
-- verts_fNN.hex, tris_fNN.hex and groups_fNN.hex.
-- FRAME = 0 (unrotated) or 4 (45 degrees). Passes with "tb_frame_setup: PASS".
--------------------------------------------------------------------------
entity tb_frame_setup is
    generic (
        DATA  : string  := "../vhdl/render3d/tb_data/";
        FRAME : natural := 0
    );
end entity tb_frame_setup;

architecture sim of tb_frame_setup is
    function fname(base : string) return string is
    begin
        if FRAME < 10 then return DATA & base & "_f0" & integer'image(FRAME) & ".hex";
        else return DATA & base & "_f" & integer'image(FRAME) & ".hex"; end if;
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
        variable h16a, h16b, h16c, h16d : std_logic_vector(15 downto 0);
        variable h24 : std_logic_vector(23 downto 0);
        variable h28 : std_logic_vector(27 downto 0);
        variable h32a, h32b : std_logic_vector(31 downto 0);
        variable h20 : std_logic_vector(19 downto 0);
        variable v   : vert_t;
        variable t   : tri_t;
        variable cnt, errors, cycles : natural := 0;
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

        -- ---- vertex store ----
        file_open(f, fname("verts"), read_mode);
        for a in 0 to 2 ** VERT_AW - 1 loop
            next_line(f, l);  hex(l, h4);  hex(l, h12a);  hex(l, h12b);  hex(l, h28);
            v_addr <= to_unsigned(a, VERT_AW);
            wait until rising_edge(clock);
            wait for 1 ns;
            v := unpack_vert(v_data);
            check(v.valid = h4(0) and v.sx = signed(h12a) and v.sy = signed(h12b)
                  and v.z = signed(h28(DEPTH_W - 1 downto 0)),
                  "vertex[" & integer'image(a) & "]", errors);
        end loop;
        file_close(f);

        -- ---- triangle RAM ----
        file_open(f, fname("tris"), read_mode);
        next_line(f, l);  hex(l, h16a);  cnt := to_integer(unsigned(h16a));
        check(to_integer(tri_count) = cnt, "triangle count: got " & integer'image(to_integer(tri_count))
              & ", expected " & integer'image(cnt), errors);
        for a in 0 to cnt - 1 loop
            next_line(f, l);
            hex(l, h12a);  hex(l, h12b);  hex(l, h16a);  hex(l, h32a);  hex(l, h32b);  hex(l, h20);
            t_addr <= to_unsigned(a, TRI_AW);
            wait until rising_edge(clock);
            wait for 1 ns;
            t := unpack_tri(t_data);
            check(t.ymin = unsigned(h12a(8 downto 0)) and t.ymax = unsigned(h12b(8 downto 0))
                  and t.id = unsigned(h16a(ID_W - 1 downto 0)) and t.dzdx = signed(h32a)
                  and t.dzdy = signed(h32b) and t.color = h20,
                  "triangle[" & integer'image(a) & "]", errors);
        end loop;
        file_close(f);

        -- ---- group boxes (first only matters when count > 0) ----
        file_open(f, fname("groups"), read_mode);
        for g in 0 to NGROUPS - 1 loop
            next_line(f, l);  hex(l, h16a);  hex(l, h16b);  hex(l, h16c);  hex(l, h16d);
            check(resize(groups(g).ymin, 16) = signed(h16a) and resize(groups(g).ymax, 16) = signed(h16b)
                  and resize(groups(g).count, 16) = unsigned(h16d)
                  and (groups(g).count = 0 or resize(groups(g).first, 16) = unsigned(h16c)),
                  "group[" & integer'image(g) & "]", errors);
        end loop;
        file_close(f);

        if errors = 0 then
            report "tb_frame_setup: PASS (frame " & integer'image(FRAME) & ")";
        else
            report "tb_frame_setup: FAIL, " & integer'image(errors) & " mismatches" severity error;
        end if;
        std.env.stop;
        wait;
    end process;
end architecture sim;
