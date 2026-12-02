#include <string.h>
#include "normals.h"

// Object-space corner in Q4 (1/16 px), front surface (z = -h)
static void corner(const HeightGrid *g, int j, int i, int64_t p[3]) {
    p[0] = (int64_t)(g->x0 + (i << g->shift) - g->cx) << 4;
    p[1] = (int64_t)(g->cy - (g->y0 + (j << g->shift))) << 4;
    p[2] = -(int64_t)(g->h[j][i] >> 12);       // Q16.16 -> Q4
}

void normals_build(const HeightGrid *g, NormalStore *ns) {
    memset(ns, 0, sizeof *ns);
    for (int j = 0; j < GRID - 1; j++)
        for (int i = 0; i < GRID - 1; i++) {
            if (!(g->inside[j][i]     && g->inside[j][i + 1] &&
                  g->inside[j + 1][i] && g->inside[j + 1][i + 1])) continue;
            for (int half = 0; half < 2; half++) {
                // Same corner order as tri_corners() with flip = 0
                int64_t a[3], b[3], c[3];
                if (half == 0) { corner(g, j, i, a);     corner(g, j, i + 1, b);     corner(g, j + 1, i, c); }
                else           { corner(g, j, i + 1, a); corner(g, j + 1, i + 1, b); corner(g, j + 1, i, c); }
                int64_t u[3] = { b[0] - a[0], b[1] - a[1], b[2] - a[2] };
                int64_t w[3] = { c[0] - a[0], c[1] - a[1], c[2] - a[2] };
                int64_t n[3] = { u[1] * w[2] - u[2] * w[1],
                                 u[2] * w[0] - u[0] * w[2],
                                 u[0] * w[1] - u[1] * w[0] };

                uint64_t nn = (uint64_t)(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]);
                CHECK_UBITS("normal sqrt input", nn, SQRT_IN_BITS);
                uint32_t len = isqrt64(nn);
                if (len == 0) continue;                // degenerate: stays 0

                int16_t *out = ns->n[NORM_ADDR(j, i, half)];
                for (int k = 0; k < 3; k++) {
                    int64_t num = n[k] * (1 << NORM_FRAC);
                    CHECK_SBITS("normal divide numerator", num, DIV_NUMER_BITS);
                    CHECK_SBITS("normal divide denominator", len, DIV_DENOM_BITS);
                    CHECK_SBITS("normal component", num / len, NORM_BITS);
                    out[k] = (int16_t)(num / len);      // truncates toward zero
                }
            }
        }
}
