#include "tri_setup.h"
#include "framebuffer.h"

// Light direction (0.3, 0.5, -0.8) from gp3d.c, normalised, in Q8 (|L| ~ 256).
// -z points toward the viewer.
static const int64_t LIGHT[3] = { 77, 128, -205 };
#define AMBIENT 64                 // shade = AMBIENT + DIFFUSE * |cos|, /256
#define DIFFUSE (255 - AMBIENT)

static int32_t min3(int32_t a, int32_t b, int32_t c) {
    return a < b ? (a < c ? a : c) : (b < c ? b : c);
}
static int32_t max3(int32_t a, int32_t b, int32_t c) {
    return a > b ? (a > c ? a : c) : (b > c ? b : c);
}
static int64_t abs64(int64_t v) { return v < 0 ? -v : v; }

// Keep a 64-bit quotient inside the 32-bit depth registers
static fix sat32(int64_t v) {
    if (v > INT32_MAX) return INT32_MAX;
    if (v < INT32_MIN) return INT32_MIN;
    return (fix)v;
}

static uint32_t shade_color(const ScreenVert *a, const ScreenVert *b,
                            const ScreenVert *c) {
    int64_t ux = b->px - a->px, uy = b->py - a->py, uz = b->pz - a->pz;
    int64_t wx = c->px - a->px, wy = c->py - a->py, wz = c->pz - a->pz;
    int64_t n[3] = { uy * wz - uz * wy, uz * wx - ux * wz, ux * wy - uy * wx };
    // Shift big normals down so n.n can't overflow 64 bits (direction kept)
    while (abs64(n[0]) > (1 << 30) || abs64(n[1]) > (1 << 30) || abs64(n[2]) > (1 << 30))
        for (int k = 0; k < 3; k++) n[k] >>= 1;

    uint32_t len = isqrt64((uint64_t)(n[0] * n[0] + n[1] * n[1] + n[2] * n[2]));
    uint32_t shade = AMBIENT;
    if (len) {
        uint64_t dot = (uint64_t)abs64(n[0] * LIGHT[0] + n[1] * LIGHT[1] + n[2] * LIGHT[2]);
        shade += (uint32_t)((DIFFUSE * dot) / ((uint64_t)len * 256));
        if (shade > 255) shade = 255;
    }
    uint32_t r = ((OBJ_COLOR >> 16) & 0xFF) * shade >> 8;
    uint32_t g = ((OBJ_COLOR >>  8) & 0xFF) * shade >> 8;
    uint32_t bl = (OBJ_COLOR & 0xFF) * shade >> 8;
    return pack686((r << 16) | (g << 8) | bl);
}

static void emit(TriStore *ts, const ScreenVert *a, const ScreenVert *b,
                 const ScreenVert *c) {
    if (!a->valid || !b->valid || !c->valid) return;
    if (ts->count >= MAX_TRIS) return;

    int64_t area = (int64_t)(b->sx - a->sx) * (c->sy - a->sy)
                 - (int64_t)(c->sx - a->sx) * (b->sy - a->sy);
    if (area == 0) return;                      // zero-area sliver
    if (area < 0) {                             // make it counter-clockwise
        const ScreenVert *t = b; b = c; c = t;
        area = -area;
    }

    TriSetup *t = &ts->t[ts->count];
    int32_t xmin = min3(a->sx, b->sx, c->sx), xmax = max3(a->sx, b->sx, c->sx);
    int32_t ymin = min3(a->sy, b->sy, c->sy), ymax = max3(a->sy, b->sy, c->sy);
    if (xmin < 0) xmin = 0;
    if (ymin < 0) ymin = 0;
    if (xmax > SCREEN_W - 1) xmax = SCREEN_W - 1;
    if (ymax > SCREEN_H - 1) ymax = SCREEN_H - 1;
    if (xmin > xmax || ymin > ymax) return;     // entirely off screen
    t->xmin = (int16_t)xmin; t->xmax = (int16_t)xmax;
    t->ymin = (int16_t)ymin; t->ymax = (int16_t)ymax;

    t->x0 = a->sx; t->y0 = a->sy;
    t->x1 = b->sx; t->y1 = b->sy;
    t->x2 = c->sx; t->y2 = c->sy;

    // Depth plane through the 3 vertices (Cramer's rule; area is the
    // determinant). One divide per slope per triangle, none per pixel.
    int64_t dx1 = b->sx - a->sx, dy1 = b->sy - a->sy, dz1 = b->z - a->z;
    int64_t dx2 = c->sx - a->sx, dy2 = c->sy - a->sy, dz2 = c->z - a->z;
    t->z0   = a->z;
    t->dzdx = sat32((dz1 * dy2 - dz2 * dy1) / area);
    t->dzdy = sat32((dx1 * dz2 - dx2 * dz1) / area);

    t->color = shade_color(a, b, c);
    ts->count++;
}

void tri_setup_build(const HeightGrid *g, const VertStore *vs, TriStore *ts) {
    ts->count = 0;
    for (int layer = 0; layer < 2; layer++)
        for (int j = 0; j < GRID - 1; j++)
            for (int i = 0; i < GRID - 1; i++) {
                // A cell is drawn only if all 4 corners are inside the shape
                if (!(g->inside[j][i]     && g->inside[j][i + 1] &&
                      g->inside[j + 1][i] && g->inside[j + 1][i + 1])) continue;
                const ScreenVert *a = &vs->v[layer][j][i];
                const ScreenVert *b = &vs->v[layer][j][i + 1];
                const ScreenVert *c = &vs->v[layer][j + 1][i];
                const ScreenVert *d = &vs->v[layer][j + 1][i + 1];
                emit(ts, a, b, c);
                emit(ts, b, d, c);
            }
}
