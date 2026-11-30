// normals -- unit face normals, computed ONCE per shape (VHDL status,
// "setup speed" decision). Per frame, tri_setup only rotates them for
// shading, so no square root or shade divide is needed in vertical blanking.
//
// Only the front surface is stored: a back triangle has the same x, y and
// negated z at every corner, so its normal is the front one with nz negated
// (up to sign, and shading ignores sign).
//
// Future VHDL: part of shape_builder. An FSM over the grid cells, one isqrt
// and 3 divides per triangle, writing a normal RAM (2048 x 36 bits).
#ifndef NORMALS_H
#define NORMALS_H

#include <stdint.h>
#include "inflate.h"

#define NORM_FRAC 10                  // components are Q2.10 (1.0 = 1024)
#define NORM_BITS 12                  // signed width of each component

// Address = row j (5 bits) | column i (5 bits) | half (1 bit)
#define NORM_ADDR(j, i, half) (((j) << 6) | ((i) << 1) | (half))
#define NORM_N (1 << 11)

typedef struct {
    int16_t n[NORM_N][3];             // (nx, ny, nz); all 0 if degenerate
} NormalStore;

void normals_build(const HeightGrid *g, NormalStore *ns);

#endif
