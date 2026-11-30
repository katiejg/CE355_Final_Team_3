#include <stdio.h>
#include "vertex_buffer.h"

void vb_clear(VertexBuffer *vb) {
    vb->count = 0;
}

int vb_place(VertexBuffer *vb, int x, int y) {
    if (vb->count >= MAX_POINTS) return 0;
    if (x < 0) x = 0;
    if (x > SCREEN_W - 1) x = SCREEN_W - 1;
    if (y < 0) y = 0;
    if (y > SCREEN_H - 1) y = SCREEN_H - 1;
    vb->p[vb->count].x = (int16_t)x;
    vb->p[vb->count].y = (int16_t)y;
    vb->count++;
    return 1;
}

int vb_load_file(VertexBuffer *vb, const char *path) {
    FILE *fp = fopen(path, "r");
    if (!fp) { perror(path); return -1; }

    vb_clear(vb);
    char line[128];
    int x, y, seen = 0;
    while (fgets(line, sizeof line, fp)) {
        if (line[0] == '#') continue;
        if (sscanf(line, "%d %d", &x, &y) != 2) continue;
        seen++;
        vb_place(vb, x, y);
    }
    fclose(fp);

    if (seen > MAX_POINTS)
        fprintf(stderr, "%s: %d points, only the first %d are used\n",
                path, seen, MAX_POINTS);
    return vb->count;
}
