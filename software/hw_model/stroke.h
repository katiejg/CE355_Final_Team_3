// stroke -- smooth closed curve through the placed points (Catmull-Rom).
// Future VHDL: a counter over (point i, step s) feeding 4 multiply-adds;
// the 4 weights per step come from a tiny ROM (CURVE_STEPS x 4 entries).
#ifndef STROKE_H
#define STROKE_H

#include "vertex_buffer.h"

typedef struct {
    Point p[MAX_OUTLINE];                  // closed polygon, screen px
    int   count;
} Outline;

// count * CURVE_STEPS outline points for count >= 3; fewer than 3 points
// can't enclose anything, so they are copied through unchanged.
void stroke_build(const VertexBuffer *vb, Outline *out);

#endif
