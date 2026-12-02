// dump -- software only. Writes each pipeline stage's output as hex text,
// one RAM word per line in RAM address order, for the VHDL testbenches to
// load and compare against (VHDL status, Q20).
//
// Every field is a separate hex token, zero-padded to a multiple of 4 bits;
// signed fields are two's complement at that padded width. Formats:
//
//   points.hex         line 1: count (2 hex)
//                      32 lines: x y                 (3 hex each, 10-bit)
//   outline.hex        line 1: count (3 hex)
//                      count lines: x y              (3 hex each, 12-bit signed)
//   grid.hex           line 1: x0 y0 shift cx cy     (4 hex each, 16-bit signed)
//                      1024 lines, j*32 + i: inside height  (1 hex, 6 hex Q16.16)
//   normals.hex        2048 lines, (j << 6) | (i << 1) | half:
//                      nx ny nz                      (3 hex each, 12-bit signed Q2.10)
//   verts_fNN.hex      2048 lines, layer*1024 + j*32 + i:
//                      valid sx sy z                 (1, 3, 3, 7 hex; all 0 when not valid)
//   tris_fNN.hex       line 1: count (4 hex)
//                      count lines: ymin ymax id dzdx dzdy color
//                      (3, 3, 4, 8, 8, 5 hex)
//   groups_fNN.hex     62 lines: ymin ymax first count  (4 hex each, 16-bit signed)
//   obj_fNN.hex        307200 lines, y*640 + x: covered color  (1, 5 hex)
//   frame_fNN.hex      307200 lines: RGB686 with background (5 hex)
#ifndef DUMP_H
#define DUMP_H

#include "vertex_buffer.h"
#include "stroke.h"
#include "inflate.h"
#include "normals.h"
#include "transform.h"
#include "tri_setup.h"
#include "framebuffer.h"

// Once per shape. Returns 0 on success.
int dump_shape(const char *dir, const VertexBuffer *vb, const Outline *o,
               const HeightGrid *g, const NormalStore *ns);

// Once per dumped frame. Returns 0 on success.
int dump_frame(const char *dir, int frame, const VertStore *vs,
               const TriStore *ts, const Framebuffer *fb);

#endif
