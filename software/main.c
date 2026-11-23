// SOFTWARE REFERENCE MODEL
// Renders a rotated wireframe cube into a 640x480 framebuffer -> out.ppm
#include <stdio.h>
#include <stdlib.h>
#include <math.h>

#define W 640
#define H 480
static unsigned char fb[H][W][3];          // RGB888 framebuffer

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

int main(void) {
    float v[8][3] = {{-1,-1,-1},{1,-1,-1},{1,1,-1},{-1,1,-1},
                     {-1,-1, 1},{1,-1, 1},{1,1, 1},{-1,1, 1}};
    int e[12][2] = {{0,1},{1,2},{2,3},{3,0},{4,5},{5,6},
                    {6,7},{7,4},{0,4},{1,5},{2,6},{3,7}};
    int sx[8], sy[8];
    float a = 0.6f, b = 0.4f;               // rotation angles (Y, X)

    // step 1 - 3D transform + perspective projection
    for (int i = 0; i < 8; i++) {
        float x = v[i][0], y = v[i][1], z = v[i][2];
        // rotate about Y, then X
        float x1 =  x*cosf(a) + z*sinf(a), z1 = -x*sinf(a) + z*cosf(a);
        float y1 =  y*cosf(b) - z1*sinf(b), z2 =  y*sinf(b) + z1*cosf(b);
        z2 += 4.0f;                          // push in front of camera
        // perspective projection: divide by depth
        float f = 300.0f;                    // focal length in pixels
        sx[i] = (int)(W/2 + f * x1 / z2);
        sy[i] = (int)(H/2 - f * y1 / z2);
    }

    // step 2 - rasterize (wireframe for now)
    // TODO: filled triangles with edge functions + z-buffer
    for (int i = 0; i < 12; i++)
        line(sx[e[i][0]], sy[e[i][0]], sx[e[i][1]], sy[e[i][1]]);

    FILE *fp = fopen("out.ppm", "wb");
    if (!fp) { perror("out.ppm"); return 1; }
    fprintf(fp, "P6\n%d %d\n255\n", W, H);
    fwrite(fb, 1, sizeof fb, fp);
    fclose(fp);
    return 0;
}
