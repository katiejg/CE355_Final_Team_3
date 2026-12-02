// tri_setup -- walk the grid cells, form triangles, and precompute what the
// rasterizer can't cheaply work out per pixel:
//   * depth slopes: z(x, y) = z0 + dzdx*(x - x0) + dzdy*(y - y0)
//     (z0 and the corners are NOT stored: raster reads them back from the
//     vertex store using the triangle's cell ID)
//   * flat shade: the shape's stored unit normal (normals.c) rotated by this
//     frame's angles, dotted with the light (two-sided, like gp3d.c)
//   * the lines each triangle covers, and one box per group of triangles
//     (one group = one cell row on one surface) so raster can skip whole
//     groups that miss the line
// Future VHDL: an FSM over the grid; per triangle 2 divides (depth slopes,
// issued back to back) and 6 multiplies (normal rotation); results go to a
// triangle RAM (MAX_TRIS slim entries) and a 62-entry group register file.
#ifndef TRI_SETUP_H
#define TRI_SETUP_H

#include <stdint.h>
#include "transform.h"
#include "normals.h"

// ---- cell ID: which grid cell and which half a triangle came from ----
//   [12]    layer  0 = front, 1 = back
//   [11:7]  row    cell row j (0..GRID-2)
//   [6:2]   col    cell column i (0..GRID-2)
//   [1]     half   0 = corners (i,j) (i+1,j) (i,j+1)
//                  1 = corners (i+1,j) (i+1,j+1) (i,j+1)
//   [0]     flip   corners 1 and 2 swapped to make the triangle
//                  counter-clockwise on screen
#define ID_BITS 13

// Depth slopes are stored as Q16.16 in 32 bits (decision Q7, VHDL status).
// Quotients beyond the 32-bit range saturate. (24-bit Q8.16 was tried: it
// fit in less memory but changed up to 16 px per frame.)
#define SLOPE_BITS 32
#define SLOPE_MAX  INT32_MAX
#define SLOPE_MIN  INT32_MIN

// One slim triangle entry: ~115 bits in hardware
typedef struct {
    int16_t  ymin, ymax;   // lines covered, clipped to the screen (9 + 9 bits)
    uint16_t id;           // cell ID (13 bits)
    int32_t  dzdx, dzdy;   // depth slopes, Q16.16 (32 + 32 bits)
    uint32_t color;        // RGB686, shade applied (20 bits)
} TriEntry;

// One group box: all triangles from one cell row on one surface. They sit
// next to each other in the triangle RAM: indices first .. first+count-1.
// An empty group has ymin > ymax, so it never matches a line.
#define NGROUPS (2 * (GRID - 1))   // 62
typedef struct {
    int16_t  ymin, ymax;           // union of its triangles' lines
    uint16_t first, count;
} TriGroup;

typedef struct {
    TriEntry t[MAX_TRIS];
    int      count;
    TriGroup g[NGROUPS];
} TriStore;

// ry, rx: this frame's rotation (same as transform), for shading.
void tri_setup_build(const HeightGrid *g, const NormalStore *ns, const VertStore *vs,
                     int ry, int rx, TriStore *ts);

// Decode a cell ID to its 3 corners in the vertex store, counter-clockwise
// on screen. Corner 0's depth is the triangle's z0. Used by raster; in
// hardware this is the address logic for 3 vertex-store reads.
void tri_corners(const VertStore *vs, uint16_t id, const ScreenVert *c[3]);

#endif
