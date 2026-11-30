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

// Keep a quotient inside the SLOPE_BITS-wide slope fields
static int32_t sat_slope(int64_t v) {
    if (v > SLOPE_MAX) return SLOPE_MAX;
    if (v < SLOPE_MIN) return SLOPE_MIN;
    return (int32_t)v;
}

static uint16_t make_id(int layer, int j, int i, int half, int flip) {
    return (uint16_t)((layer << 12) | (j << 7) | (i << 2) | (half << 1) | flip);
}

void tri_corners(const VertStore *vs, uint16_t id, const ScreenVert *c[3]) {
    int layer = (id >> 12) & 1;
    int j     = (id >> 7) & 0x1F;
    int i     = (id >> 2) & 0x1F;
    int half  = (id >> 1) & 1;
    int flip  = id & 1;
    const ScreenVert (*v)[GRID] = vs->v[layer];
    if (half == 0) { c[0] = &v[j][i];     c[1] = &v[j][i + 1];     c[2] = &v[j + 1][i]; }
    else           { c[0] = &v[j][i + 1]; c[1] = &v[j + 1][i + 1]; c[2] = &v[j + 1][i]; }
    if (flip) { const ScreenVert *t = c[1]; c[1] = c[2]; c[2] = t; }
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

// Set up one triangle (layer, cell j/i, half) if it's visible. Returns 1 if
// an entry was written.
static int emit(TriStore *ts, const VertStore *vs, int layer, int j, int i, int half) {
    if (ts->count >= MAX_TRIS) return 0;

    const ScreenVert *c[3];
    tri_corners(vs, make_id(layer, j, i, half, 0), c);
    const ScreenVert *a = c[0], *b = c[1], *d = c[2];
    if (!a->valid || !b->valid || !d->valid) return 0;

    int64_t area = (int64_t)(b->sx - a->sx) * (d->sy - a->sy)
                 - (int64_t)(d->sx - a->sx) * (b->sy - a->sy);
    if (area == 0) return 0;                    // zero-area sliver
    int flip = 0;
    if (area < 0) {                             // make it counter-clockwise
        const ScreenVert *t = b; b = d; d = t;
        area = -area;
        flip = 1;
    }

    // Skip triangles entirely off screen. Only the line range is stored;
    // raster recomputes the column range from the corners.
    int32_t xmin = min3(a->sx, b->sx, d->sx), xmax = max3(a->sx, b->sx, d->sx);
    int32_t ymin = min3(a->sy, b->sy, d->sy), ymax = max3(a->sy, b->sy, d->sy);
    if (xmin < 0) xmin = 0;
    if (ymin < 0) ymin = 0;
    if (xmax > SCREEN_W - 1) xmax = SCREEN_W - 1;
    if (ymax > SCREEN_H - 1) ymax = SCREEN_H - 1;
    if (xmin > xmax || ymin > ymax) return 0;

    TriEntry *t = &ts->t[ts->count];
    t->ymin = (int16_t)ymin;
    t->ymax = (int16_t)ymax;
    t->id   = make_id(layer, j, i, half, flip);

    // Depth plane through the 3 corners (Cramer's rule; area is the
    // determinant). One divide per slope per triangle, none per pixel.
    int64_t dx1 = b->sx - a->sx, dy1 = b->sy - a->sy, dz1 = b->z - a->z;
    int64_t dx2 = d->sx - a->sx, dy2 = d->sy - a->sy, dz2 = d->z - a->z;
    t->dzdx = sat_slope((dz1 * dy2 - dz2 * dy1) / area);
    t->dzdy = sat_slope((dx1 * dz2 - dx2 * dz1) / area);

    t->color = shade_color(a, b, d);
    ts->count++;
    return 1;
}

void tri_setup_build(const HeightGrid *g, const VertStore *vs, TriStore *ts) {
    ts->count = 0;
    for (int layer = 0; layer < 2; layer++)
        for (int j = 0; j < GRID - 1; j++) {
            // One group per cell row per surface; its triangles are the
            // ones emitted during this row, so they're contiguous.
            TriGroup *grp = &ts->g[layer * (GRID - 1) + j];
            grp->first = (uint16_t)ts->count;
            grp->ymin  = SCREEN_H;                  // empty: ymin > ymax
            grp->ymax  = -1;

            for (int i = 0; i < GRID - 1; i++) {
                // A cell is drawn only if all 4 corners are inside the shape
                if (!(g->inside[j][i]     && g->inside[j][i + 1] &&
                      g->inside[j + 1][i] && g->inside[j + 1][i + 1])) continue;
                for (int half = 0; half < 2; half++) {
                    if (!emit(ts, vs, layer, j, i, half)) continue;
                    const TriEntry *t = &ts->t[ts->count - 1];
                    if (t->ymin < grp->ymin) grp->ymin = t->ymin;
                    if (t->ymax > grp->ymax) grp->ymax = t->ymax;
                }
            }
            grp->count = (uint16_t)(ts->count - grp->first);
        }
}
