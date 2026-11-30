#include "raster.h"

// Edge function: > 0 when p is to the left of a->b (inside, for a
// counter-clockwise triangle). In hardware this is an accumulator that adds
// (ay - by) per x step; computing it directly here gives the same integers.
static int64_t edge(int32_t ax, int32_t ay, int32_t bx, int32_t by,
                    int32_t px, int32_t py) {
    return (int64_t)(bx - ax) * (py - ay) - (int64_t)(by - ay) * (px - ax);
}

void raster_frame(const TriStore *ts, Framebuffer *fb) {
    static fix      line_z[SCREEN_W];
    static uint32_t line_c[SCREEN_W];
    const uint32_t  bg = pack686(BG_COLOR);

    for (int y = 0; y < SCREEN_H; y++) {
        for (int x = 0; x < SCREEN_W; x++) { line_z[x] = INT32_MAX; line_c[x] = bg; }

        for (int k = 0; k < ts->count; k++) {
            const TriSetup *t = &ts->t[k];
            if (y < t->ymin || y > t->ymax) continue;
            for (int x = t->xmin; x <= t->xmax; x++) {
                if (edge(t->x0, t->y0, t->x1, t->y1, x, y) < 0) continue;
                if (edge(t->x1, t->y1, t->x2, t->y2, x, y) < 0) continue;
                if (edge(t->x2, t->y2, t->x0, t->y0, x, y) < 0) continue;
                // Same value an accumulator stepping by dzdx / dzdy reaches
                int64_t z = t->z0 + (int64_t)t->dzdx * (x - t->x0)
                                  + (int64_t)t->dzdy * (y - t->y0);
                if (z < line_z[x]) {
                    line_z[x] = z < INT32_MIN ? INT32_MIN : (fix)z;
                    line_c[x] = t->color;
                }
            }
        }
        fb_write_row(fb, y, line_c);
    }
}
