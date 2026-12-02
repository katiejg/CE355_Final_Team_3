// config.h -- shared constants.
// Future VHDL: a package of constants (or top-level generics).
#ifndef CONFIG_H
#define CONFIG_H

// ---- display ----
#define SCREEN_W 640
#define SCREEN_H 480

// ---- vertex_buffer ----
#define MAX_POINTS 32                 // most vertices the user can place

// ---- stroke (Catmull-Rom curve) ----
#define CURVE_STEPS_LOG2 3
#define CURVE_STEPS (1 << CURVE_STEPS_LOG2)       // samples per segment (8)
#define MAX_OUTLINE (MAX_POINTS * CURVE_STEPS)    // 256 outline points

// ---- inflate ----
#define GRID 32                       // height grid is GRID x GRID vertices
#define INFLATE_K 6                   // height = K * sqrt(px to outline edge)

// ---- sin_rom ----
#define SIN_BITS 8
#define SIN_N (1 << SIN_BITS)         // 256 angle steps per full turn

// ---- transform ----
#define FOCAL 512                     // focal length in px
#define CAM_DIST 512                  // object depth; = FOCAL so the drawing
                                      // projects 1:1 when not rotated
#define NEAR_Z_PX 64                  // vertices nearer than this are dropped

// ---- tri_setup ----
// Each grid cell = 2 triangles on the front + 2 on the back.
#define MAX_TRIS (4 * (GRID - 1) * (GRID - 1))   // 3844

// ---- VHDL widths (see vhdl/3d-render-vhdl-status.md) ----
#define DIV_NUMER_BITS 40             // shared lpm_divide: numerator (Q10)
#define DIV_DENOM_BITS 32             //                    denominator
#define SQRT_IN_BITS   40             // shared altsqrt radicand (Q9)
#define DEPTH_BITS     27             // z in vertex store + line z-buffer (Q6)

// ---- colors (RGB888; packed to RGB686 on the way into the frame buffer) ----
#define BG_COLOR  0x202028
#define OBJ_COLOR 0x40C050             // green = PALETTE[0] (render_pkg.vhd), switches SW2-3 = 00

#endif
