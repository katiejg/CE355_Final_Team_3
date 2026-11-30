// inflate -- turn the 2D outline into a pillow-shaped height grid.
// Same idea as Katie's gp3d.c inflate(): height = K * sqrt(distance to the
// outline). Changed so it fits in hardware:
//   * fixed GRID x GRID grid; cell size is a power of two (a shift, no divide)
//   * inside test multiplies instead of divides
//   * distance to the edge comes from a 2-pass chamfer distance transform on
//     the grid (only adds and mins) instead of exact point-to-segment
//     distance (a divide and a sqrt per segment per cell)
//   * vertices on the edge of the drawn mesh get height 0, so the front
//     and back surfaces meet and the shape has no open seam
// Future VHDL: an FSM over a GRID x GRID RAM (inside bit + distance), then a
// pass through isqrt64 to fill a GRID x GRID height RAM.
#ifndef INFLATE_H
#define INFLATE_H

#include <stdint.h>
#include "fixed.h"
#include "stroke.h"

typedef struct {
    int     x0, y0;                // screen px of grid vertex (0, 0)
    int     shift;                 // cell size = 1 << shift px
    int     cx, cy;                // outline bounding-box centre = pivot
    uint8_t inside[GRID][GRID];    // [row j][col i]
    fix     h[GRID][GRID];         // height in px, Q16.16 (0 if outside)
    int     n_inside;              // stats only
} HeightGrid;

void inflate_build(const Outline *o, HeightGrid *g);

#endif
