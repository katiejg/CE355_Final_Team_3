library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- REFERENCE: From Lab 5 (Image Processor) of COMP_ENG 355
-- Removed the digit displays; the filter bank is replaced by the 3D
-- renderer (render3d), with the cursor and point list in front of it.

-- ai usage: used claude ai for bug fixes and filling in some basic code such as declarations
--------------------------------------------------------------------------
-- Draw in 3D -- image processor.  Structural only.
--
--                +-------------+          +------+
--   cam_clk ---->|             |--wr_en-->|      |
--   cam_vs ----->| video_store |-wr_addr->|      |
--   cam_de ----->|    WRITE    |-wr_data->|      |
--   cam_pixel -->|             |  20bits  |      |
--    24bits      +-------------+          | bram |
--                                         |      |
--   keys_n(4:0)  +----------------+       |      |
--   ------------>| cursor_control |       |      |
--                +----------------+       |      |
--         cursor_x/y |   | place          |      |
--                    |   v                |      |
--   done_n ------->+------------+         |      |
--                  | point_list |         |      |
--                  +------------+         |      |
--                        | pt_*, build    |      |
--                        v                |      |
--   pixel_req -->+--------------+         |      |
--   frame_sync ->|   render3d   |-rd_addr>|      |
--                |     READ     |<rd_data-|      |
--                +--------------+         +------+
--                   |       |
--                 pixel   missed
--
-- video_store writes the camera into the frame buffer exactly as before.
-- render3d takes the place of filters on the read side: same handshake
-- (address advances on pixel_req, frame_sync restarts it), and it draws
-- the cursor, the placed points and the 3D object over the camera.
--
-- Controls (all active low):
--     keys_n(0) down   keys_n(1) up   keys_n(2) right   keys_n(3) left
--     keys_n(4) place a point at the cursor
--     done_n    build the 3D shape from the points (3 or more)
--     reset     clears everything
--     feat_sw_n play features (switches; down = on):
--       (1:0) SW3,SW2 colour   00 green 01 blue 10 red 11 purple  (on build)
--       (3:2) SW5,SW4 puffy    00 normal 01 flat 10 puffy 11 extra flat
--       (4)   SW6     move (bob + breathe), live
--
-- The display side is not a clock domain at all: hdmi divides the system
-- clock down to the pixel rate and hands over pixel_req.  The camera side
-- is a second domain; video_store samples cam_clk as an ordinary signal.
--------------------------------------------------------------------------
entity image_processor is
    generic (
        IMG_W            : natural := 640;
        IMG_H            : natural := 480;
        ADDR_W           : natural := 19;
        DEBOUNCE_TICKS   : natural := 2**20;
        HOLD_DELAY_TICKS : natural := 40_000_000;      -- cursor key repeat
        REPEAT_TICKS     : natural := 4_000_000;
        FRAMES_PER_STEP  : positive := 4               -- spin speed
    );
    port (
        -- ---- system ----
        clock       : in  std_logic;
        reset       : in  std_logic;                       -- active high

        -- ---- camera side (write), 25 MHz ----
        cam_clk     : in  std_logic;                       -- sampled, not a clock
        cam_vs      : in  std_logic;                       -- frame valid
        cam_de      : in  std_logic;                       -- pixel valid
        cam_pixel   : in  std_logic_vector(23 downto 0);   -- RGB888

        -- ---- control ----
        keys_n      : in  std_logic_vector(4 downto 0);    -- ACTIVE LOW: down, up, right, left, place
        done_n      : in  std_logic;                       -- ACTIVE LOW: build the shape

        -- ---- display side (read), same clock, pixel rate enable ----
        pixel_req   : in  std_logic;                        -- next active pixel
        frame_sync  : in  std_logic;                        -- holds address at 0

        pixel       : out std_logic_vector(23 downto 0);    -- RGB888
        pixel_valid : out std_logic;                        -- pixel is this one

        -- ---- debug ----
        missed      : out std_logic;                        -- a line ran out of time

        -- ---- play features (last, so older port maps still work) ----
        feat_sw_n   : in  std_logic_vector(4 downto 0) := (others => '1')  -- ACTIVE LOW: SW6..SW2
    );
end entity image_processor;


architecture structural of image_processor is

    --------------------------------------------------------------------
    -- Constant Declarations
    --------------------------------------------------------------------
    constant BRAM_BUFFER_SIZE   : integer := IMG_W * IMG_H;
    constant BRAM_ADDR_WIDTH    : integer := ADDR_W;
    constant BRAM_DATA_WIDTH    : integer := 20;  -- RGB686

    --------------------------------------------------------------------
    -- Component Declarations
    --------------------------------------------------------------------
    component video_store is
        generic (
            ADDR_W : natural
        );
        port (
            clock     : in  std_logic;
            reset     : in  std_logic;
            cam_clk   : in  std_logic;
            cam_vs    : in  std_logic;
            cam_de    : in  std_logic;
            cam_pixel : in  std_logic_vector(23 downto 0);
            wr_addr   : out std_logic_vector(ADDR_W - 1 downto 0);
            wr_data   : out std_logic_vector(19 downto 0);
            wr_en     : out std_logic
        );
    end component;

    component bram is
        generic (
            BRAM_BUFFER_SIZE : integer;
            BRAM_ADDR_WIDTH  : integer;
            BRAM_DATA_WIDTH  : integer
        );
        port (
            clock   : in  std_logic;
            rd_addr : in  std_logic_vector((BRAM_ADDR_WIDTH - 1) downto 0);
            wr_addr : in  std_logic_vector((BRAM_ADDR_WIDTH - 1) downto 0);
            wr_en   : in  std_logic;
            dout    : out std_logic_vector((BRAM_DATA_WIDTH - 1) downto 0);
            din     : in  std_logic_vector((BRAM_DATA_WIDTH - 1) downto 0)
        );
    end component;

    component cursor_control is
        generic (
            IMG_W            : natural;
            IMG_H            : natural;
            START_X          : natural;
            START_Y          : natural;
            STEP             : natural;
            DEBOUNCE_TICKS   : natural;
            HOLD_DELAY_TICKS : natural;
            REPEAT_TICKS     : natural
        );
        port (
            clock    : in  std_logic;
            reset    : in  std_logic;
            keys_n   : in  std_logic_vector(4 downto 0);
            cursor_x : out unsigned(9 downto 0);
            cursor_y : out unsigned(9 downto 0);
            place    : out std_logic
        );
    end component;

    component point_list is
        generic (
            MAX_POINTS     : natural;
            DEBOUNCE_TICKS : natural
        );
        port (
            clock    : in  std_logic;
            reset    : in  std_logic;
            place    : in  std_logic;
            cursor_x : in  unsigned(9 downto 0);
            cursor_y : in  unsigned(9 downto 0);
            done_n   : in  std_logic;
            pt_we    : out std_logic;
            pt_addr  : out unsigned(4 downto 0);
            pt_x     : out unsigned(9 downto 0);
            pt_y     : out unsigned(9 downto 0);
            pt_count : out unsigned(5 downto 0);
            build    : out std_logic
        );
    end component;

    component render3d is
        generic (
            FRAMES_PER_STEP : positive
        );
        port (
            clock       : in  std_logic;
            reset       : in  std_logic;
            pt_we       : in  std_logic;
            pt_addr     : in  unsigned(4 downto 0);
            pt_x        : in  unsigned(9 downto 0);
            pt_y        : in  unsigned(9 downto 0);
            pt_count    : in  unsigned(5 downto 0);
            build       : in  std_logic;
            overlay_en  : in  std_logic;
            cursor_x    : in  unsigned(9 downto 0);
            cursor_y    : in  unsigned(9 downto 0);
            pixel_req   : in  std_logic;
            frame_sync  : in  std_logic;
            cam_rd_addr : out std_logic_vector(18 downto 0);
            cam_rd_data : in  std_logic_vector(19 downto 0);
            pixel       : out std_logic_vector(23 downto 0);
            pixel_valid : out std_logic;
            missed      : out std_logic;
            color_sel   : in  unsigned(1 downto 0);
            puff_sel    : in  unsigned(1 downto 0);
            move_en     : in  std_logic
        );
    end component;

    --------------------------------------------------------------------
    -- Signal Declarations
    --------------------------------------------------------------------
    -- camera -> frame buffer -> renderer
    signal wr_addr    : std_logic_vector(ADDR_W - 1 downto 0);
    signal wr_data    : std_logic_vector(19 downto 0);
    signal wr_en      : std_logic;
    signal rd_addr    : std_logic_vector(ADDR_W - 1 downto 0);
    signal rd_data    : std_logic_vector(19 downto 0);

    -- cursor -> point list -> renderer
    signal cursor_x   : unsigned(9 downto 0);
    signal cursor_y   : unsigned(9 downto 0);
    signal place      : std_logic;
    signal pt_we      : std_logic;
    signal pt_addr    : unsigned(4 downto 0);
    signal pt_x       : unsigned(9 downto 0);
    signal pt_y       : unsigned(9 downto 0);
    signal pt_count   : unsigned(5 downto 0);
    signal build      : std_logic;

    -- feature switches: 2-flop synchroniser, then active high
    signal feat_meta, feat_sync : std_logic_vector(4 downto 0);
    signal feat_on    : std_logic_vector(4 downto 0);
    signal color_sel  : unsigned(1 downto 0);
    signal puff_sel   : unsigned(1 downto 0);

begin

    -- Feature switches are slow levels: synchronise, invert (down = on).
    -- Colour and puffiness are only read when done is pressed, movement is
    -- read once per frame, so no debounce is needed.
    feat_process : process (clock, reset)
    begin
        if (reset = '1') then
            feat_meta <= (others => '1');
            feat_sync <= (others => '1');
        elsif (rising_edge(clock)) then
            feat_meta <= feat_sw_n;
            feat_sync <= feat_meta;
        end if;
    end process feat_process;
    feat_on   <= not feat_sync;
    color_sel <= unsigned(feat_on(1 downto 0));
    puff_sel  <= unsigned(feat_on(3 downto 2));

    u_video_store : video_store
        generic map ( ADDR_W => ADDR_W )
        port map ( clock => clock,
                   reset => reset,
                   cam_clk => cam_clk,
                   cam_vs => cam_vs,
                   cam_de => cam_de,
                   cam_pixel => cam_pixel,
                   wr_addr => wr_addr,
                   wr_data => wr_data,
                   wr_en => wr_en );

    u_bram : bram
        generic map ( BRAM_BUFFER_SIZE => BRAM_BUFFER_SIZE,
                      BRAM_ADDR_WIDTH => BRAM_ADDR_WIDTH,
                      BRAM_DATA_WIDTH => BRAM_DATA_WIDTH )
        port map ( clock => clock,
                   rd_addr => rd_addr,
                   wr_addr => wr_addr,
                   wr_en => wr_en,
                   dout => rd_data,
                   din => wr_data );

    u_cursor_control : cursor_control
        generic map ( IMG_W => IMG_W,
                      IMG_H => IMG_H,
                      START_X => IMG_W / 2,
                      START_Y => IMG_H / 2,
                      STEP => 8,
                      DEBOUNCE_TICKS => DEBOUNCE_TICKS,
                      HOLD_DELAY_TICKS => HOLD_DELAY_TICKS,
                      REPEAT_TICKS => REPEAT_TICKS )
        port map ( clock => clock,
                   reset => reset,
                   keys_n => keys_n,
                   cursor_x => cursor_x,
                   cursor_y => cursor_y,
                   place => place );

    u_point_list : point_list
        generic map ( MAX_POINTS => 32,
                      DEBOUNCE_TICKS => DEBOUNCE_TICKS )
        port map ( clock => clock,
                   reset => reset,
                   place => place,
                   cursor_x => cursor_x,
                   cursor_y => cursor_y,
                   done_n => done_n,
                   pt_we => pt_we,
                   pt_addr => pt_addr,
                   pt_x => pt_x,
                   pt_y => pt_y,
                   pt_count => pt_count,
                   build => build );

    u_render3d : render3d
        generic map ( FRAMES_PER_STEP => FRAMES_PER_STEP )
        port map ( clock => clock,
                   reset => reset,
                   pt_we => pt_we,
                   pt_addr => pt_addr,
                   pt_x => pt_x,
                   pt_y => pt_y,
                   pt_count => pt_count,
                   build => build,
                   overlay_en => '1',                     -- cursor + points always shown
                   cursor_x => cursor_x,
                   cursor_y => cursor_y,
                   pixel_req => pixel_req,
                   frame_sync => frame_sync,
                   cam_rd_addr => rd_addr,
                   cam_rd_data => rd_data,
                   pixel => pixel,
                   pixel_valid => pixel_valid,
                   missed => missed,
                   color_sel => color_sel,
                   puff_sel => puff_sel,
                   move_en => feat_on(4) );

end architecture structural;
