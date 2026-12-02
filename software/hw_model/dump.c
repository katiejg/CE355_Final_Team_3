#include <stdio.h>
#include "dump.h"

// Value as two's complement, masked to `bits` (a multiple of 4)
static unsigned long long tc(long long v, int bits) {
    return (unsigned long long)v & ((bits >= 64) ? ~0ULL : ((1ULL << bits) - 1));
}

static FILE *open_out(const char *dir, const char *name, int frame) {
    char path[512];
    if (frame < 0) snprintf(path, sizeof path, "%s/%s.hex", dir, name);
    else           snprintf(path, sizeof path, "%s/%s_f%02d.hex", dir, name, frame);
    FILE *fp = fopen(path, "w");
    if (!fp) perror(path);
    return fp;
}

int dump_shape(const char *dir, const VertexBuffer *vb, const Outline *o,
               const HeightGrid *g, const NormalStore *ns) {
    FILE *fp;

    if (!(fp = open_out(dir, "points", -1))) return 1;
    fprintf(fp, "%02X\n", vb->count);
    for (int k = 0; k < MAX_POINTS; k++)
        fprintf(fp, "%03X %03X\n", k < vb->count ? vb->p[k].x : 0,
                                   k < vb->count ? vb->p[k].y : 0);
    fclose(fp);

    if (!(fp = open_out(dir, "outline", -1))) return 1;
    fprintf(fp, "%03X\n", o->count);
    for (int k = 0; k < o->count; k++)
        fprintf(fp, "%03llX %03llX\n", tc(o->p[k].x, 12), tc(o->p[k].y, 12));
    fclose(fp);

    if (!(fp = open_out(dir, "grid", -1))) return 1;
    fprintf(fp, "%04llX %04llX %04llX %04llX %04llX\n", tc(g->x0, 16),
            tc(g->y0, 16), tc(g->shift, 16), tc(g->cx, 16), tc(g->cy, 16));
    for (int j = 0; j < GRID; j++)
        for (int i = 0; i < GRID; i++)
            fprintf(fp, "%X %06llX\n", g->inside[j][i], tc(g->h[j][i], 24));
    fclose(fp);

    if (!(fp = open_out(dir, "normals", -1))) return 1;
    for (int k = 0; k < NORM_N; k++)
        fprintf(fp, "%03llX %03llX %03llX\n", tc(ns->n[k][0], 12),
                tc(ns->n[k][1], 12), tc(ns->n[k][2], 12));
    fclose(fp);
    return 0;
}

int dump_frame(const char *dir, int frame, const VertStore *vs,
               const TriStore *ts, const Framebuffer *fb) {
    FILE *fp;

    if (!(fp = open_out(dir, "verts", frame))) return 1;
    for (int layer = 0; layer < 2; layer++)
        for (int j = 0; j < GRID; j++)
            for (int i = 0; i < GRID; i++) {
                const ScreenVert *v = &vs->v[layer][j][i];
                if (!v->valid) { fprintf(fp, "0 000 000 0000000\n"); continue; }
                fprintf(fp, "1 %03llX %03llX %07llX\n",
                        tc(v->sx, 12), tc(v->sy, 12), tc(v->z, 28));
            }
    fclose(fp);

    if (!(fp = open_out(dir, "tris", frame))) return 1;
    fprintf(fp, "%04X\n", ts->count);
    for (int k = 0; k < ts->count; k++) {
        const TriEntry *t = &ts->t[k];
        fprintf(fp, "%03llX %03llX %04X %08llX %08llX %05X\n",
                tc(t->ymin, 12), tc(t->ymax, 12), t->id,
                tc(t->dzdx, 32), tc(t->dzdy, 32), t->color);
    }
    fclose(fp);

    if (!(fp = open_out(dir, "groups", frame))) return 1;
    for (int k = 0; k < NGROUPS; k++) {
        const TriGroup *g = &ts->g[k];
        fprintf(fp, "%04llX %04llX %04X %04X\n", tc(g->ymin, 16), tc(g->ymax, 16),
                g->first, g->count);
    }
    fclose(fp);

    if (!(fp = open_out(dir, "obj", frame))) return 1;
    for (int y = 0; y < SCREEN_H; y++)
        for (int x = 0; x < SCREEN_W; x++)
            fprintf(fp, "%X %05X\n", fb->covered[y][x],
                    fb->covered[y][x] ? (unsigned)fb->px[y][x] : 0u);
    fclose(fp);

    if (!(fp = open_out(dir, "frame", frame))) return 1;
    for (int y = 0; y < SCREEN_H; y++)
        for (int x = 0; x < SCREEN_W; x++)
            fprintf(fp, "%05X\n", (unsigned)fb->px[y][x]);
    fclose(fp);
    return 0;
}
