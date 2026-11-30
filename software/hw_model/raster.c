#include "raster.h"

// Edge function: > 0 when p is to the left of a->b (inside, for a
// counter-clockwise triangle). In hardware this is an accumulator that adds
// (ay - by) per x step; computing it directly here gives the same integers.
static int64_t edge(const ScreenVert *a, const ScreenVert *b, int32_t px, int32_t py) {
    return (int64_t)(b->sx - a->sx) * (py - a->sy)
         - (int64_t)(b->sy - a->sy) * (px - a->sx);
}

static int32_t min3(int32_t a, int32_t b, int32_t c) {
    return a < b ? (a < c ? a : c) : (b < c ? b : c);
}
static int32_t max3(int32_t a, int32_t b, int32_t c) {
    return a > b ? (a > c ? a : c) : (b > c ? b : c);
}

static void draw_span(const TriEntry *t, const ScreenVert *c[3], int y,
                      fix line_z[SCREEN_W], uint32_t line_c[SCREEN_W]) {
    // Column range, recomputed from the corners (not stored)
    int32_t xmin = min3(c[0]->sx, c[1]->sx, c[2]->sx);
    int32_t xmax = max3(c[0]->sx, c[1]->sx, c[2]->sx);
    if (xmin < 0) xmin = 0;
    if (xmax > SCREEN_W - 1) xmax = SCREEN_W - 1;

    for (int x = xmin; x <= xmax; x++) {
        if (edge(c[0], c[1], x, y) < 0) continue;
        if (edge(c[1], c[2], x, y) < 0) continue;
        if (edge(c[2], c[0], x, y) < 0) continue;
        // z0 is corner 0's depth. Same value an accumulator stepping by
        // dzdx / dzdy reaches.
        int64_t z = c[0]->z + (int64_t)t->dzdx * (x - c[0]->sx)
                            + (int64_t)t->dzdy * (y - c[0]->sy);
        CHECK_SBITS("pixel depth", z, DEPTH_BITS);
        if (z < line_z[x]) {
            line_z[x] = z < INT32_MIN ? INT32_MIN : (fix)z;
            line_c[x] = t->color;
        }
    }
}

void raster_frame(const TriStore *ts, const VertStore *vs, Framebuffer *fb) {
    static fix      line_z[SCREEN_W];
    static uint32_t line_c[SCREEN_W];
    static uint8_t  line_cov[SCREEN_W];
    const uint32_t  bg = pack686(BG_COLOR);

    for (int y = 0; y < SCREEN_H; y++) {
        for (int x = 0; x < SCREEN_W; x++) { line_z[x] = INT32_MAX; line_c[x] = bg; }

        for (int gi = 0; gi < NGROUPS; gi++) {
            const TriGroup *grp = &ts->g[gi];
            if (y < grp->ymin || y > grp->ymax) continue;          // whole group off this line
            for (int k = grp->first; k < grp->first + grp->count; k++) {
                const TriEntry *t = &ts->t[k];
                if (y < t->ymin || y > t->ymax) continue;          // triangle off this line
                const ScreenVert *c[3];
                tri_corners(vs, t->id, c);                          // 3 vertex-store reads
                draw_span(t, c, y, line_z, line_c);
            }
        }
        for (int x = 0; x < SCREEN_W; x++) line_cov[x] = line_z[x] != INT32_MAX;
        fb_write_row(fb, y, line_c, line_cov);
    }
}
