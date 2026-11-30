// tri_setup -- walk the grid cells, form triangles, and precompute
// everything the rasterizer needs per triangle, so the per-pixel work is
// only adds and compares.
//   * bounding box (clipped to the screen)
//   * depth plane: z(x, y) = z0 + dzdx*(x - x0) + dzdy*(y - y0)
//   * flat shade from the face normal (two-sided, like gp3d.c)
// Future VHDL: an FSM over the grid; per triangle one divider pass for the
// depth slopes, one isqrt64 + one divide for the shade; results go to a
// triangle RAM (MAX_TRIS entries) that the rasterizer reads every line.
#ifndef TRI_SETUP_H
#define TRI_SETUP_H

#include <stdint.h>
#include "transform.h"

typedef struct {
    int16_t  xmin, xmax, ymin, ymax;   // screen bbox, already clipped
    int32_t  x0, y0, x1, y1, x2, y2;   // vertices, counter-clockwise on screen
    fix      z0, dzdx, dzdy;           // depth plane, Q16.16
    uint32_t color;                    // RGB686, shade applied
} TriSetup;

typedef struct {
    TriSetup t[MAX_TRIS];
    int      count;
} TriStore;

void tri_setup_build(const HeightGrid *g, const VertStore *vs, TriStore *ts);

#endif
