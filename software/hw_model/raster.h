// raster -- scanline rasterizer with a ONE-LINE z-buffer.
// A full 640x480 z-buffer (~4.9 Mbit) doesn't fit next to the frame buffer
// (300 of 358 M20K used). Instead, each screen line is built in a 640-entry
// depth buffer + 640-entry colour buffer (about 2 M20K), then written to the
// frame buffer as a whole row.
// Per line: every triangle whose bbox covers the line is scanned across its
// bbox; a pixel is drawn if all 3 edge functions are >= 0 and its depth is
// nearer than the line z-buffer.
// Future VHDL: line FSM (y counter) -> triangle RAM reader -> x counter with
// 3 edge accumulators + 1 depth accumulator (adds only) -> line buffers ->
// frame buffer write port.
#ifndef RASTER_H
#define RASTER_H

#include "tri_setup.h"
#include "framebuffer.h"

void raster_frame(const TriStore *ts, Framebuffer *fb);

#endif
