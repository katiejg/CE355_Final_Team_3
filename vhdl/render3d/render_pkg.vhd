library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

--------------------------------------------------------------------------
-- render_pkg -- constants, widths and RAM word layouts for the 3D renderer.
--
-- C reference: software/hw_model/config.h (constants) and the dump formats
-- in software/hw_model/dump.h. Every width here is a decision in
-- vhdl/3d-render-vhdl-status.md, and the C model checks values against the
-- same widths (CHECK_SBITS / CHECK_UBITS).
--------------------------------------------------------------------------
package render_pkg is

    -- ---- screen ----
    constant SCREEN_W : natural := 640;
    constant SCREEN_H : natural := 480;

    -- ---- shape ----
    constant MAX_POINTS       : natural := 32;
    constant CURVE_STEPS_LOG2 : natural := 3;
    constant CURVE_STEPS      : natural := 2 ** CURVE_STEPS_LOG2;      -- 8
    constant MAX_OUTLINE      : natural := MAX_POINTS * CURVE_STEPS;   -- 256
    constant GRID             : natural := 32;                         -- vertices per side
    constant INFLATE_K        : natural := 6;
    -- Puffiness: K picked by switches SW4-SW5 when a shape is built
    -- (00 normal, 01 flat, 10 puffy, 11 extra flat).  Capped at 8: K = 10
    -- left only ~50 of 3,200 clocks spare on the slowest line.
    type k_array_t is array (0 to 3) of natural range 0 to 15;
    constant PUFF_K           : k_array_t := (INFLATE_K, 3, 8, 2);

    -- ---- movement (switch SW6): bob +-BOB_PX and breathe (camera
    -- distance +-48 px, about +-10% size), triangle wave over 128 frames
    constant MOVE_PHASE_W : natural := 7;               -- 128 frames, ~2.1 s
    constant BOB_W        : natural := 6;               -- signed px, -10 .. 9
    constant BREATHE_W    : natural := 8;               -- signed px, -48 .. 46

    -- ---- view ----
    constant FOCAL_LOG2 : natural := 9;                 -- FOCAL = 512, a shift
    constant CAM_DIST   : natural := 512;
    constant NEAR_Z_PX  : natural := 64;
    constant TILT       : natural := 16;                -- rotation about X, sin_rom steps
    constant SPIN_STEP  : natural := 8;                 -- Y steps per animation step

    -- ---- triangles ----
    constant MAX_TRIS : natural := 3844;                -- 4 * 31 * 31
    constant NGROUPS  : natural := 2 * (GRID - 1);      -- 62

    -- ---- colours (RGB888) ----
    -- Object colour: picked from PALETTE by switches SW2-SW3 when a shape is
    -- built (00 green, 01 blue, 10 red, 11 purple).  C: config.h PALETTE.
    type rgb_array_t is array (0 to 3) of std_logic_vector(23 downto 0);
    constant PALETTE      : rgb_array_t := (x"40C050",      -- green
                                            x"3070E0",      -- blue
                                            x"E03838",      -- red
                                            x"9848D0");     -- purple
    constant OBJ_COLOR    : std_logic_vector(23 downto 0) := PALETTE(0);
    constant BG_COLOR     : std_logic_vector(23 downto 0) := x"202028";
    constant CURSOR_COLOR : std_logic_vector(23 downto 0) := x"FFFFFF";
    constant POINT_COLOR  : std_logic_vector(23 downto 0) := x"FF3030";

    -- ---- widths (decisions Q5-Q12) ----
    constant DIV_NUMER_W : natural := 40;
    constant DIV_DENOM_W : natural := 32;
    constant DIV_TAG_W   : natural := 52;              -- widest user: tri_setup
    constant DIV_LATENCY : natural := DIV_NUMER_W + 2; -- 42: div_pipe (1 bit per stage)
    constant SQRT_IN_W   : natural := 40;
    constant SQRT_OUT_W  : natural := 20;
    constant COORD_W     : natural := 12;              -- screen x / y, signed
    constant DEPTH_W     : natural := 27;              -- z, Q16.16, signed
    constant SLOPE_W     : natural := 32;              -- dzdx / dzdy, Q16.16
    constant HEIGHT_W    : natural := 24;              -- inflate height, Q16.16
    constant NORM_W      : natural := 12;              -- normal component, Q2.10
    constant NORM_FRAC   : natural := 10;
    constant DIST_W      : natural := 8;               -- chamfer distance
    constant ID_W        : natural := 13;              -- triangle cell ID
    constant ANGLE_W     : natural := 8;               -- sin_rom steps

    -- ---- RAM address widths ----
    constant POINT_AW   : natural := 5;
    constant OUTLINE_AW : natural := 8;
    constant GRID_AW    : natural := 10;               -- j & i
    constant NORM_AW    : natural := 11;               -- j & i & half
    constant VERT_AW    : natural := 11;               -- layer & j & i
    constant TRI_AW     : natural := 12;

    -- ---- RAM word widths ----
    constant POINT_DW   : natural := 20;               -- x(10) y(10)
    constant OUTLINE_DW : natural := 24;               -- x(12) y(12), signed
    constant GRID_DW    : natural := 25;               -- inside(1) h(24)
    constant NORM_DW    : natural := 36;               -- nx ny nz (12 each)
    constant VERT_DW    : natural := 52;               -- valid sx sy z
    constant TRI_DW     : natural := 115;              -- ymin ymax id dzdx dzdy color

    -- ---- projected vertex (vertex store word) ----
    type vert_t is record
        valid : std_logic;
        sx    : signed(COORD_W - 1 downto 0);
        sy    : signed(COORD_W - 1 downto 0);
        z     : signed(DEPTH_W - 1 downto 0);
    end record;
    constant VERT_NONE : vert_t := ('0', (others => '0'), (others => '0'), (others => '0'));
    function pack_vert(v : vert_t) return std_logic_vector;
    function unpack_vert(w : std_logic_vector(VERT_DW - 1 downto 0)) return vert_t;

    -- ---- slim triangle entry (triangle RAM word) ----
    type tri_t is record
        ymin  : unsigned(8 downto 0);
        ymax  : unsigned(8 downto 0);
        id    : unsigned(ID_W - 1 downto 0);
        dzdx  : signed(SLOPE_W - 1 downto 0);
        dzdy  : signed(SLOPE_W - 1 downto 0);
        color : std_logic_vector(19 downto 0);         -- RGB686
    end record;
    function pack_tri(t : tri_t) return std_logic_vector;
    function unpack_tri(w : std_logic_vector(TRI_DW - 1 downto 0)) return tri_t;

    -- ---- group box (registers) ----
    type group_t is record
        ymin  : signed(10 downto 0);                   -- empty group: ymin > ymax
        ymax  : signed(10 downto 0);
        first : unsigned(TRI_AW - 1 downto 0);
        count : unsigned(TRI_AW - 1 downto 0);
    end record;
    constant GROUP_EMPTY : group_t := (to_signed(SCREEN_H, 11), to_signed(-1, 11),
                                       (others => '0'), (others => '0'));
    type group_array_t is array (0 to NGROUPS - 1) of group_t;

    -- ---- placed points, for the compositor's overlay ----
    type point_t is record
        x : unsigned(9 downto 0);
        y : unsigned(9 downto 0);
    end record;
    type point_array_t is array (0 to MAX_POINTS - 1) of point_t;

    -- ---- cell ID: layer(1) j(5) i(5) half(1) flip(1) ----
    function make_id(layer : std_logic; j, i : unsigned(4 downto 0);
                     half, flip : std_logic) return unsigned;

end package render_pkg;


package body render_pkg is

    function pack_vert(v : vert_t) return std_logic_vector is
    begin
        return v.valid & std_logic_vector(v.sx) & std_logic_vector(v.sy)
               & std_logic_vector(v.z);
    end function;

    function unpack_vert(w : std_logic_vector(VERT_DW - 1 downto 0)) return vert_t is
        variable v : vert_t;
    begin
        v.valid := w(51);
        v.sx    := signed(w(50 downto 39));
        v.sy    := signed(w(38 downto 27));
        v.z     := signed(w(26 downto 0));
        return v;
    end function;

    function pack_tri(t : tri_t) return std_logic_vector is
    begin
        return std_logic_vector(t.ymin) & std_logic_vector(t.ymax)
               & std_logic_vector(t.id) & std_logic_vector(t.dzdx)
               & std_logic_vector(t.dzdy) & t.color;
    end function;

    function unpack_tri(w : std_logic_vector(TRI_DW - 1 downto 0)) return tri_t is
        variable t : tri_t;
    begin
        t.ymin  := unsigned(w(114 downto 106));
        t.ymax  := unsigned(w(105 downto 97));
        t.id    := unsigned(w(96 downto 84));
        t.dzdx  := signed(w(83 downto 52));
        t.dzdy  := signed(w(51 downto 20));
        t.color := w(19 downto 0);
        return t;
    end function;

    function make_id(layer : std_logic; j, i : unsigned(4 downto 0);
                     half, flip : std_logic) return unsigned is
    begin
        return unsigned(layer & std_logic_vector(j) & std_logic_vector(i) & half & flip);
    end function;

end package body render_pkg;
