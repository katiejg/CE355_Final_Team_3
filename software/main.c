// SOFTWARE REFERENCE MODEL
// Renders a rotated wireframe cube into a 640x480 framebuffer.
//   out.ppm   - image to look at
//   frame.hex - RGB686 frame-buffer contents for the VHDL testbench
//
// All geometry math is fixed-point so the model can match the VHDL bit for
// bit. Floating point appears only in init_sin_lut(), which stands in for
// the ROM contents the hardware will load.
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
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

int main(void) {
    init_sin_lut();

    int v[8][3] = {{-1,-1,-1},{1,-1,-1},{1,1,-1},{-1,1,-1},
                   {-1,-1, 1},{1,-1, 1},{1,1, 1},{-1,1, 1}};
    // Triangle mesh: 2 per face. Winding is counter-clockwise when the
    // face is viewed from OUTSIDE the cube (right-hand rule -> outward
    // normal), so back-face culling can be added from the sign of the
    // screen-space area alone.
    int t[12][3] = {
        {0,3,2},{0,2,1},   // z = -1
        {4,5,6},{4,6,7},   // z = +1
        {0,4,7},{0,7,3},   // x = -1
        {1,2,6},{1,6,5},   // x = +1
        {0,1,5},{0,5,4},   // y = -1
        {3,7,6},{3,6,2},   // y = +1
    };
    int sx[8], sy[8];

    // Rotation angles in LUT steps (2*pi / 256 rad each)
    int a = 24, b = 16;                     // about Y ~0.59 rad, about X ~0.39 rad
    fix ca = fcos(a), sa = fsin(a);
    fix cb = fcos(b), sb = fsin(b);
    const fix CAM_Z = I2F(4);               // push cube in front of camera
    const int F     = 300;                  // focal length in pixels

    // step 1 - 3D transform + perspective projection
    for (int i = 0; i < 8; i++) {
        fix x = I2F(v[i][0]), y = I2F(v[i][1]), z = I2F(v[i][2]);
        // rotate about Y, then X
        fix x1 =  fmul(x, ca) + fmul(z, sa);
        fix z1 = -fmul(x, sa) + fmul(z, ca);
        fix y1 =  fmul(y, cb) - fmul(z1, sb);
        fix z2 =  fmul(y, sb) + fmul(z1, cb) + CAM_Z;
        // Perspective divide. F * x1 / z2: the Q16.16 scales cancel, so the
        // quotient is already whole pixels. C integer division truncates
        // toward zero; the VHDL divider must do the same.
        sx[i] = W/2 + (int)(((int64_t)F * x1) / z2);
        sy[i] = H/2 - (int)(((int64_t)F * y1) / z2);
    }

    // step 2 - rasterize (wireframe for now)
    // TODO: filled triangles with edge functions + z-buffer
    for (int i = 0; i < 12; i++) {
        for (int k = 0; k < 3; k++) {
            int a0 = t[i][k], a1 = t[i][(k + 1) % 3];
            line(sx[a0], sy[a0], sx[a1], sy[a1]);
        }
    }

    FILE *fp = fopen("out.ppm", "wb");
    if (!fp) { perror("out.ppm"); return 1; }
    fprintf(fp, "P6\n%d %d\n255\n", W, H);
    fwrite(fb, 1, sizeof fb, fp);
    fclose(fp);

    return write_hex("frame.hex");
}
