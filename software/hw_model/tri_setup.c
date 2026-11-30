#include "tri_setup.h"
#include "framebuffer.h"
#include "sin_rom.h"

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

// Flat shade from the shape's stored unit normal, rotated by this frame's
// angles (same rotation as transform: Y, then X). The normal is unit length
// (Q2.10), so |n . L| needs no square root and no divide:
//   shade = AMBIENT + DIFFUSE * |n . L| / (1024 * 256)
typedef struct { fix ca, sa, cb, sb; } Rot;

static uint32_t shade_color(const NormalStore *ns, const Rot *r,
                            int layer, int j, int i, int half) {
    const int16_t *n0 = ns->n[NORM_ADDR(j, i, half)];
    fix nx = n0[0], ny = n0[1];
    fix nz = layer ? -n0[2] : n0[2];          // back surface: mirror in z
    fix x1 =  fmul(nx, r->ca) + fmul(nz, r->sa);
    fix z1 = -fmul(nx, r->sa) + fmul(nz, r->ca);
    fix y1 =  fmul(ny, r->cb) - fmul(z1, r->sb);
    fix z2 =  fmul(ny, r->sb) + fmul(z1, r->cb);

    int64_t dot = abs64(x1 * LIGHT[0] + y1 * LIGHT[1] + z2 * LIGHT[2]);
    uint32_t shade = AMBIENT + (uint32_t)((DIFFUSE * dot) >> (NORM_FRAC + 8));
    if (shade > 255) shade = 255;

    uint32_t cr = ((OBJ_COLOR >> 16) & 0xFF) * shade >> 8;
    uint32_t cg = ((OBJ_COLOR >>  8) & 0xFF) * shade >> 8;
    uint32_t cb = (OBJ_COLOR & 0xFF) * shade >> 8;
    return pack686((cr << 16) | (cg << 8) | cb);
}

// Set up one triangle (layer, cell j/i, half) if it's visible. Returns 1 if
// an entry was written.
static int emit(TriStore *ts, const VertStore *vs, const NormalStore *ns,
                const Rot *r, int layer, int j, int i, int half) {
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
    int64_t numzx = dz1 * dy2 - dz2 * dy1, numzy = dx1 * dz2 - dx2 * dz1;
    CHECK_SBITS("slope divide numerator (dzdx)", numzx, DIV_NUMER_BITS);
    CHECK_SBITS("slope divide numerator (dzdy)", numzy, DIV_NUMER_BITS);
    CHECK_SBITS("slope divide denominator (area)", area, DIV_DENOM_BITS);
    CHECK_SBITS("slope dzdx", numzx / area, SLOPE_BITS);
    CHECK_SBITS("slope dzdy", numzy / area, SLOPE_BITS);
    t->dzdx = sat_slope(numzx / area);
    t->dzdy = sat_slope(numzy / area);

    t->color = shade_color(ns, r, layer, j, i, half);
    ts->count++;
    return 1;
}

void tri_setup_build(const HeightGrid *g, const NormalStore *ns, const VertStore *vs,
                     int ry, int rx, TriStore *ts) {
    Rot r = { cos_rom(ry), sin_rom(ry), cos_rom(rx), sin_rom(rx) };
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
                    if (!emit(ts, vs, ns, &r, layer, j, i, half)) continue;
                    const TriEntry *t = &ts->t[ts->count - 1];
                    if (t->ymin < grp->ymin) grp->ymin = t->ymin;
                    if (t->ymax > grp->ymax) grp->ymax = t->ymax;
                }
            }
            grp->count = (uint16_t)(ts->count - grp->first);
        }
}
