#include <string.h>
#include "inflate.h"

// Even-odd crossing test. gp3d.c's version divides:
//     x < xi + (xj - xi) * (y - yi) / (yj - yi)
// Multiplying both sides by dy = yj - yi (and flipping the comparison when
// dy < 0) gives the same answer with no divide.
static int inside_poly(const Outline *o, int x, int y) {
    int in = 0, n = o->count;
    for (int i = 0, j = n - 1; i < n; j = i++) {
        int xi = o->p[i].x, yi = o->p[i].y;
        int xj = o->p[j].x, yj = o->p[j].y;
        if ((yi > y) != (yj > y)) {
            int32_t lhs = (int32_t)(x - xi) * (yj - yi);
            int32_t rhs = (int32_t)(xj - xi) * (y - yi);
            if (yj > yi ? lhs < rhs : lhs > rhs) in = !in;
        }
    }
    return in;
}

// Chamfer distance in grid steps: 2 per straight step, 3 per diagonal step
// (3/2 approximates sqrt(2)). Cells off the grid count as outside.
#define CH_STRAIGHT 2
#define CH_DIAG     3
#define CH_INF      0xFFFF

static uint16_t dist[GRID][GRID];

static uint16_t at(int i, int j) {
    if (i < 0 || i >= GRID || j < 0 || j >= GRID) return 0;
    return dist[j][i];
}

static uint16_t min16(uint16_t a, int b) {
    return b < a ? (uint16_t)b : a;
}

void inflate_build(const Outline *o, HeightGrid *g) {
    memset(g, 0, sizeof *g);
    if (o->count < 3) return;

    // ---- bounding box -> pivot, cell size, grid origin ----
    int minx = o->p[0].x, maxx = minx, miny = o->p[0].y, maxy = miny;
    for (int k = 1; k < o->count; k++) {
        if (o->p[k].x < minx) minx = o->p[k].x;
        if (o->p[k].x > maxx) maxx = o->p[k].x;
        if (o->p[k].y < miny) miny = o->p[k].y;
        if (o->p[k].y > maxy) maxy = o->p[k].y;
    }
    int span = (maxx - minx > maxy - miny) ? maxx - minx : maxy - miny;
    int s = 0;
    while (((GRID - 1) << s) < span) s++;      // smallest power-of-2 cell
    g->shift = s;
    g->cx = (minx + maxx) >> 1;
    g->cy = (miny + maxy) >> 1;
    g->x0 = g->cx - (((GRID - 1) << s) >> 1);  // grid centred on the shape
    g->y0 = g->cy - (((GRID - 1) << s) >> 1);

    // ---- inside mask ----
    for (int j = 0; j < GRID; j++)
        for (int i = 0; i < GRID; i++) {
            g->inside[j][i] = (uint8_t)inside_poly(o, g->x0 + (i << s),
                                                      g->y0 + (j << s));
            g->n_inside += g->inside[j][i];
        }

    // ---- chamfer distance: forward pass (top-left to bottom-right) ----
    for (int j = 0; j < GRID; j++)
        for (int i = 0; i < GRID; i++) {
            if (!g->inside[j][i]) { dist[j][i] = 0; continue; }
            uint16_t d = CH_INF;
            d = min16(d, at(i - 1, j)     + CH_STRAIGHT);
            d = min16(d, at(i,     j - 1) + CH_STRAIGHT);
            d = min16(d, at(i - 1, j - 1) + CH_DIAG);
            d = min16(d, at(i + 1, j - 1) + CH_DIAG);
            dist[j][i] = d;
        }
    // ---- backward pass (bottom-right to top-left) ----
    for (int j = GRID - 1; j >= 0; j--)
        for (int i = GRID - 1; i >= 0; i--) {
            if (!g->inside[j][i]) continue;
            uint16_t d = dist[j][i];
            d = min16(d, at(i + 1, j)     + CH_STRAIGHT);
            d = min16(d, at(i,     j + 1) + CH_STRAIGHT);
            d = min16(d, at(i + 1, j + 1) + CH_DIAG);
            d = min16(d, at(i - 1, j + 1) + CH_DIAG);
            dist[j][i] = d;
        }

    // ---- heights ----
    // A vertex with ANY of its 8 neighbours outside (distance <= CH_DIAG)
    // sits on the edge of the drawn mesh, so it gets height 0: the front
    // and back surfaces then meet there and the silhouette has no holes.
    // e = distance past that edge, in half cells. Distance in px is
    // (e / 2) << shift, so e << shift is twice that.
    // sqrt(px) in Q16.16 = sqrt(px * 2^32) = sqrt((e << shift) * 2^31).
    for (int j = 0; j < GRID; j++)
        for (int i = 0; i < GRID; i++) {
            if (!g->inside[j][i]) continue;
            int e = dist[j][i] > CH_DIAG ? dist[j][i] - CH_DIAG : 0;
            uint64_t twice_px = (uint64_t)e << s;
            CHECK_UBITS("inflate sqrt input", twice_px << 31, SQRT_IN_BITS);
            g->h[j][i] = INFLATE_K * (fix)isqrt64(twice_px << 31);
        }
}
