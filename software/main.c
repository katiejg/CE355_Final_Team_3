// SOFTWARE REFERENCE MODEL
// Renders an animation of several wireframe cubes, each with its own
// position, rotation and motion, into a 640x480 framebuffer.
//   frames/NNN.ppm - one image per frame, to look at
//   frame.hex      - frame 0's RGB686 frame-buffer contents for the testbench
//
// All geometry math is fixed-point so the model can match the VHDL bit for
// bit. Floating point appears only in init_sin_lut(), which stands in for
// the ROM contents the hardware will load.
#define _POSIX_C_SOURCE 200809L   // for usleep() under -std=c99
#include <signal.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <math.h>

#define W 640
#define H 480
static unsigned char fb[H][W][3];          // RGB888 framebuffer

// ---------------------------------------------------------------------------
// Q16.16 fixed point: 16 integer bits, 16 fraction bits, two's complement.
// ---------------------------------------------------------------------------
typedef int32_t fix;
#define FRAC 16
#define ONE  (1 << FRAC)
#define I2F(i) ((fix)(i) * ONE)

// 32x32 -> 64-bit product, then drop 16 fraction bits. The >> on a negative
// value is an arithmetic shift (rounds toward -inf), the same as
// shift_right() on a VHDL signed.
static fix fmul(fix a, fix b) {
    return (fix)(((int64_t)a * b) >> FRAC);
}

// ---------------------------------------------------------------------------
// Sine lookup table: angles are integers, LUT_N steps per full turn.
// cos(a) = sin(a + quarter turn), so one table serves both.
// ---------------------------------------------------------------------------
#define LUT_BITS 8
#define LUT_N    (1 << LUT_BITS)          // 256 steps = ~1.4 degrees each
#define PI       3.14159265358979323846
static fix sin_lut[LUT_N];

static void init_sin_lut(void) {
    for (int i = 0; i < LUT_N; i++)
        sin_lut[i] = (fix)lround(sin(2.0 * PI * i / LUT_N) * ONE);
}
static fix fsin(int a) { return sin_lut[a & (LUT_N - 1)]; }
static fix fcos(int a) { return sin_lut[(a + LUT_N / 4) & (LUT_N - 1)]; }

static void put(int x, int y, int r, int g, int b) {
    if (x < 0 || x >= W || y < 0 || y >= H) return;
    fb[y][x][0] = r; fb[y][x][1] = g; fb[y][x][2] = b;
}

// Bresenham: integer-only, maps directly to hardware
static void line(int x0, int y0, int x1, int y1) {
    int dx = abs(x1 - x0), sx = x0 < x1 ? 1 : -1;
    int dy = -abs(y1 - y0), sy = y0 < y1 ? 1 : -1;
    int err = dx + dy;
    for (;;) {
        put(x0, y0, 255, 255, 255);
        if (x0 == x1 && y0 == y1) break;
        int e2 = 2 * err;
        if (e2 >= dy) { err += dy; x0 += sx; }
        if (e2 <= dx) { err += dx; y0 += sy; }
    }
}

// Same bit layout as pack686() in pixel_pkg.vhd:
//   [19:14] = R[7:2]   [13:6] = G[7:0]   [5:0] = B[7:2]
static uint32_t pack686(const unsigned char p[3]) {
    return ((uint32_t)(p[0] >> 2) << 14) | ((uint32_t)p[1] << 6) | (p[2] >> 2);
}

// Frame-buffer image for the testbench: one RGB686 word per line as 5 hex
// digits (exactly 20 bits, so hread() fills a std_logic_vector(19 downto 0)),
// in frame-buffer address order: addr = row*640 + col, 307200 lines.
static int write_hex(const char *path) {
    FILE *fp = fopen(path, "w");
    if (!fp) { perror(path); return 1; }
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++)
            fprintf(fp, "%05X\n", (unsigned)pack686(fb[y][x]));
    fclose(fp);
    return 0;
}

static int write_ppm(const char *path) {
    FILE *fp = fopen(path, "wb");
    if (!fp) { perror(path); return 1; }
    fprintf(fp, "P6\n%d %d\n255\n", W, H);
    fwrite(fb, 1, sizeof fb, fp);
    fclose(fp);
    return 0;
}

// ---------------------------------------------------------------------------
// Cube mesh, shared by every object.
// Triangle mesh: 2 per face. Winding is counter-clockwise when the face is
// viewed from OUTSIDE the cube (right-hand rule -> outward normal), so
// back-face culling can be added from the sign of the screen-space area.
// ---------------------------------------------------------------------------
#define NV 8
#define NT 12
static const int cube_v[NV][3] = {
    {-1,-1,-1},{1,-1,-1},{1,1,-1},{-1,1,-1},
    {-1,-1, 1},{1,-1, 1},{1,1, 1},{-1,1, 1}};
static const int cube_t[NT][3] = {
    {0,3,2},{0,2,1},   // z = -1
    {4,5,6},{4,6,7},   // z = +1
    {0,4,7},{0,7,3},   // x = -1
    {1,2,6},{1,6,5},   // x = +1
    {0,1,5},{0,5,4},   // y = -1
    {3,7,6},{3,6,2},   // y = +1
};

// One object = position (Q16.16, camera space) + rotation (LUT steps),
// plus how much each changes per frame.
typedef struct {
    fix x, y, z;           // position; camera at origin looking down +z
    int ry, rx;            // rotation about Y then X, in LUT steps
    fix vx, vy, vz;        // velocity per frame
    int dry, drx;          // spin per frame, in LUT steps
} Object;

#define F      300         // focal length in pixels
#define NEAR_Z (ONE / 4)   // vertices closer than this can't be projected

// step 1 - 3D transform + perspective projection, then
// step 2 - rasterize (wireframe for now)
static void draw_object(const Object *o) {
    fix ca = fcos(o->ry), sa = fsin(o->ry);
    fix cb = fcos(o->rx), sb = fsin(o->rx);
    int sx[NV], sy[NV];

    for (int i = 0; i < NV; i++) {
        fix x = I2F(cube_v[i][0]), y = I2F(cube_v[i][1]), z = I2F(cube_v[i][2]);
        // rotate about Y, then X
        fix x1 =  fmul(x, ca) + fmul(z, sa);
        fix z1 = -fmul(x, sa) + fmul(z, ca);
        fix y1 =  fmul(y, cb) - fmul(z1, sb);
        fix z2 =  fmul(y, sb) + fmul(z1, cb);
        // translate to the object's position
        x1 += o->x; y1 += o->y; z2 += o->z;
        // Skip the whole object if any vertex is at or behind the camera
        // (no clipping yet; the divide below would blow up).
        if (z2 < NEAR_Z) return;
        // Perspective divide. F * x1 / z2: the Q16.16 scales cancel, so the
        // quotient is already whole pixels. C integer division truncates
        // toward zero; the VHDL divider must do the same.
        sx[i] = W/2 + (int)(((int64_t)F * x1) / z2);
        sy[i] = H/2 - (int)(((int64_t)F * y1) / z2);
    }

    // TODO: filled triangles with edge functions + z-buffer
    for (int i = 0; i < NT; i++) {
        for (int k = 0; k < 3; k++) {
            int a0 = cube_t[i][k], a1 = cube_t[i][(k + 1) % 3];
            line(sx[a0], sy[a0], sx[a1], sy[a1]);
        }
    }
}

// ---------------------------------------------------------------------------
// Live mode: spin one cube forever and show the framebuffer in the terminal.
// Each character cell covers an 8x16 pixel block, split into a top and a
// bottom 8x8 half drawn with half-block characters, so 640x480 -> 80x30.
// A half is lit if ANY pixel in it is lit, so 1-pixel lines don't vanish.
// ---------------------------------------------------------------------------
#define CELL_W 8
#define CELL_H 8
static volatile sig_atomic_t running = 1;
static void on_sigint(int sig) { (void)sig; running = 0; }

static int block_lit(int bx, int by) {
    for (int y = by * CELL_H; y < (by + 1) * CELL_H; y++)
        for (int x = bx * CELL_W; x < (bx + 1) * CELL_W; x++)
            if (fb[y][x][0] | fb[y][x][1] | fb[y][x][2]) return 1;
    return 0;
}

static void show_terminal(void) {
    fputs("\x1b[H", stdout);                       // cursor to top-left
    for (int row = 0; row < H / (2 * CELL_H); row++) {
        for (int col = 0; col < W / CELL_W; col++) {
            int top = block_lit(col, 2 * row), bot = block_lit(col, 2 * row + 1);
            fputs(top ? (bot ? "█" : "▀") : (bot ? "▄" : " "), stdout);
        }
        fputc('\n', stdout);
    }
    fflush(stdout);
}

// axis: "y" (default), "x", or "xy"
static void run_live(const char *axis) {
    int dry = strchr(axis, 'y') ? 2 : 0;
    int drx = strchr(axis, 'x') ? 2 : 0;
    Object o = { 0, 0, I2F(4), 0, 0, 0, 0, 0, dry, drx };

    signal(SIGINT, on_sigint);
    fputs("\x1b[2J\x1b[?25l", stdout);             // clear screen, hide cursor
    while (running) {
        memset(fb, 0, sizeof fb);
        draw_object(&o);
        show_terminal();
        o.ry = (o.ry + o.dry) & (LUT_N - 1);
        o.rx = (o.rx + o.drx) & (LUT_N - 1);
        usleep(33000);                             // ~30 frames per second
    }
    fputs("\x1b[?25h\n", stdout);                  // show cursor again
}

#define NFRAMES 64         // 64 frames x 4 steps of spin = one full turn

int main(int argc, char **argv) {
    init_sin_lut();

    if (argc > 1 && strcmp(argv[1], "live") == 0) {
        run_live(argc > 2 ? argv[2] : "y");
        return 0;
    }

    Object objs[] = {
        //  x        y       z         ry  rx   vx        vy  vz  dry drx
        { I2F(-3), 0,      I2F(8),   24, 16,  0,        0,  0,  4,  0 },  // spins about Y
        { I2F( 3), 0,      I2F(8),    0, 24,  0,        0,  0,  0,  4 },  // spins about X
        { I2F(-4), I2F(2), I2F(10),   0,  0,  ONE / 8,  0,  0,  4,  4 },  // moves right, tumbles
    };
    const int nobj = sizeof objs / sizeof objs[0];

    for (int f = 0; f < NFRAMES; f++) {
        memset(fb, 0, sizeof fb);
        for (int i = 0; i < nobj; i++)
            draw_object(&objs[i]);

        char path[32];
        snprintf(path, sizeof path, "frames/%03d.ppm", f);
        if (write_ppm(path)) return 1;
        // Only frame 0 goes to the testbench; each .hex is ~1.8 MB.
        if (f == 0 && write_hex("frame.hex")) return 1;

        // advance every object to the next frame
        for (int i = 0; i < nobj; i++) {
            Object *o = &objs[i];
            o->x += o->vx; o->y += o->vy; o->z += o->vz;
            o->ry = (o->ry + o->dry) & (LUT_N - 1);
            o->rx = (o->rx + o->drx) & (LUT_N - 1);
        }
    }
    return 0;
}
