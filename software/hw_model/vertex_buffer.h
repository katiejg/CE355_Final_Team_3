// vertex_buffer -- the up-to-32 points the user places.
// Future VHDL: a 32-entry register file written by cursor_control's
// (cursor_x, cursor_y, place) outputs, plus a 6-bit count.
#ifndef VERTEX_BUFFER_H
#define VERTEX_BUFFER_H

#include <stdint.h>
#include "config.h"

typedef struct { int16_t x, y; } Point;   // screen px; 10 bits each in HW

typedef struct {
    Point p[MAX_POINTS];
    int   count;                           // 0..MAX_POINTS
} VertexBuffer;

void vb_clear(VertexBuffer *vb);

// One `place` pulse. Clamps to the screen. Returns 0 (and ignores the point)
// once the buffer is full.
int vb_place(VertexBuffer *vb, int x, int y);

// Software only: stands in for the cursor. Reads "x y" per line; blank lines
// and lines starting with # are skipped. Returns points loaded, -1 on error.
int vb_load_file(VertexBuffer *vb, const char *path);

#endif
