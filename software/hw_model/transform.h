// transform -- rotate each grid vertex, place it in front of the camera,
// and project it to the screen (perspective).
// Future VHDL: a pipeline per vertex: 6 multiplies (rotate Y, rotate X),
// 3 adds (translate), then a signed divider for x and y.
#ifndef TRANSFORM_H
#define TRANSFORM_H

#include <stdint.h>
#include "inflate.h"

typedef struct {
    int32_t sx, sy;        // screen px
    fix     z;             // camera-space depth, Q16.16 (bigger = farther)
    int32_t px, py, pz;    // camera-space position, Q4 (for shading normals)
    uint8_t valid;         // inside the shape and in front of the near plane
} ScreenVert;

typedef struct {
    // layer 0 = front surface (-h, toward the camera at rest), 1 = back (+h)
    ScreenVert v[2][GRID][GRID];
} VertStore;

// ry, rx: rotation about Y then X, in sin_rom steps. The shape spins about
// its own centre and stays where it was drawn on screen.
void transform_grid(const HeightGrid *g, int ry, int rx, VertStore *vs);

#endif
