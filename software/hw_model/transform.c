#include "transform.h"
#include "sin_rom.h"

void transform_grid(const HeightGrid *g, int ry, int rx, VertStore *vs) {
    fix ca = cos_rom(ry), sa = sin_rom(ry);
    fix cb = cos_rom(rx), sb = sin_rom(rx);
    // Put the pivot back where it was drawn, CAM_DIST in front of the camera
    fix tx = I2F(g->cx - SCREEN_W / 2);
    fix ty = I2F(SCREEN_H / 2 - g->cy);
    fix tz = I2F(CAM_DIST);

    for (int layer = 0; layer < 2; layer++)
        for (int j = 0; j < GRID; j++)
            for (int i = 0; i < GRID; i++) {
                ScreenVert *v = &vs->v[layer][j][i];
                v->valid = 0;
                if (!g->inside[j][i]) continue;

                // Object space: px relative to the pivot, y up
                fix x = I2F(g->x0 + (i << g->shift) - g->cx);
                fix y = I2F(g->cy - (g->y0 + (j << g->shift)));
                fix z = layer ? g->h[j][i] : -g->h[j][i];

                // rotate about Y, then X
                fix x1 =  fmul(x, ca) + fmul(z, sa);
                fix z1 = -fmul(x, sa) + fmul(z, ca);
                fix y1 =  fmul(y, cb) - fmul(z1, sb);
                fix z2 =  fmul(y, sb) + fmul(z1, cb);

                // translate
                x1 += tx; y1 += ty; z2 += tz;
                if (z2 < I2F(NEAR_Z_PX)) continue;

                // Perspective divide: the Q16.16 scales cancel, so the
                // quotient is whole px. Truncates toward zero, like C.
                int64_t numx = (int64_t)FOCAL * x1, numy = (int64_t)FOCAL * y1;
                CHECK_SBITS("transform divide numerator FOCAL*x1", numx, DIV_NUMER_BITS);
                CHECK_SBITS("transform divide numerator FOCAL*y1", numy, DIV_NUMER_BITS);
                CHECK_SBITS("transform divide denominator z2", z2, DIV_DENOM_BITS);
                CHECK_SBITS("vertex depth z2", z2, DEPTH_BITS);
                v->sx = SCREEN_W / 2 + (int32_t)(numx / z2);
                v->sy = SCREEN_H / 2 - (int32_t)(numy / z2);
                v->z  = z2;
                v->valid = 1;
            }
}
