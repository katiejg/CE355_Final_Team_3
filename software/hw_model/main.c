// main -- top level, wires the modules together in pipeline order.
// Future VHDL: the top-level entity plus a small control FSM that rebuilds
// the shape when the points change and redraws it every frame.
//
// usage: ./model [points.txt]       render frames/NNN.ppm + frame.hex
//        ./model --mif sin_rom.mif  write the sine ROM contents and exit
//        ./model --vhdl-sin FILE    write the sine table as a VHDL package
//        ./model --dump DIR [--frames 0,4,8] [points.txt]
//                                   also write each stage's output as hex
//                                   into DIR for the VHDL testbenches
//                                   (default frames 0 and 4); formats in dump.h
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "config.h"
#include "vertex_buffer.h"
#include "stroke.h"
#include "inflate.h"
#include "sin_rom.h"
#include "transform.h"
#include "normals.h"
#include "tri_setup.h"
#include "raster.h"
#include "framebuffer.h"
#include "dump.h"

#define NFRAMES   32
#define SPIN_STEP (SIN_N / NFRAMES)   // one full turn over the animation
#define TILT      16                  // fixed rotation about X (~22 degrees)
// Frame f is rotated f * 360/32 degrees about Y: 4 = 45, 8 = 90 (side), 16 = 180

// Module state. Static, since several are too big for the stack.
static VertexBuffer vb;
static Outline      outline;
static HeightGrid   grid;
static NormalStore  normals;
static VertStore    verts;
static TriStore     tris;
static Framebuffer  fb;

// Katie's 7-point blob from gp3d.c, scaled by 150 and centred on screen.
static const int default_points[][2] = {
    {170, 240}, {230, 105}, {350,  75}, {470, 165},
    {455, 315}, {320, 390}, {200, 345},
};

int main(int argc, char **argv) {
    sin_rom_init();

    const char *points_path = NULL, *dump_dir = NULL;
    int dump_f[NFRAMES] = {0};              // dump_f[f] = 1: dump frame f
    dump_f[0] = dump_f[4] = 1;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--mif") == 0 && i + 1 < argc)
            return sin_rom_write_mif(argv[i + 1]);
        if (strcmp(argv[i], "--vhdl-sin") == 0 && i + 1 < argc)
            return sin_rom_write_vhdl(argv[i + 1]);
        if (strcmp(argv[i], "--dump") == 0 && i + 1 < argc) { dump_dir = argv[++i]; continue; }
        if (strcmp(argv[i], "--frames") == 0 && i + 1 < argc) {
            memset(dump_f, 0, sizeof dump_f);
            for (char *t = strtok(argv[++i], ", "); t; t = strtok(NULL, ", ")) {
                int f = atoi(t);
                if (f < 0 || f >= NFRAMES) {
                    fprintf(stderr, "--frames: %d is not 0..%d\n", f, NFRAMES - 1);
                    return 1;
                }
                dump_f[f] = 1;
            }
            continue;
        }
        points_path = argv[i];
    }

    // ---- vertex_buffer ----
    if (points_path) {
        if (vb_load_file(&vb, points_path) < 0) return 1;
    } else {
        vb_clear(&vb);
        for (size_t i = 0; i < sizeof default_points / sizeof default_points[0]; i++)
            vb_place(&vb, default_points[i][0], default_points[i][1]);
    }
    if (vb.count < 3) {
        fprintf(stderr, "need at least 3 points, got %d\n", vb.count);
        return 1;
    }

    // ---- stroke, inflate, normals: once per shape ----
    stroke_build(&vb, &outline);
    inflate_build(&outline, &grid);
    normals_build(&grid, &normals);
    fix hmax = 0;
    for (int j = 0; j < GRID; j++)
        for (int i = 0; i < GRID; i++)
            if (grid.h[j][i] > hmax) hmax = grid.h[j][i];
    printf("points %d -> outline %d -> grid %dx%d, cell %d px, %d vertices inside, "
           "peak height %d px\n", vb.count, outline.count, GRID, GRID,
           1 << grid.shift, grid.n_inside, hmax >> FRAC);
    if (dump_dir && dump_shape(dump_dir, &vb, &outline, &grid, &normals)) return 1;

    // ---- transform, tri_setup, raster: every frame ----
    for (int f = 0; f < NFRAMES; f++) {
        transform_grid(&grid, f * SPIN_STEP, TILT, &verts);
        tri_setup_build(&grid, &normals, &verts, f * SPIN_STEP, TILT, &tris);
        raster_frame(&tris, &verts, &fb);

        char path[32];
        snprintf(path, sizeof path, "frames/%03d.ppm", f);
        if (fb_write_ppm(&fb, path)) return 1;
        if (f == 0) {
            printf("frame 0: %d triangles\n", tris.count);
            if (fb_write_hex(&fb, "frame.hex")) return 1;
        }
        if (dump_dir && dump_f[f] &&
            dump_frame(dump_dir, f, &verts, &tris, &fb)) return 1;
    }
    printf("wrote frames/000.ppm .. frames/%03d.ppm and frame.hex\n", NFRAMES - 1);
    return 0;
}
