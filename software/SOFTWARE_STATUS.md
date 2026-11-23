Goals:

1. 3D rendering of an object
    - **Status: partial.** `main.c` renders one cube as a wireframe: it rotates the vertices, projects them with a perspective divide, and draws lines with Bresenham.
    - Done: the cube is stored as a 12-triangle mesh. Each triangle's corners go counter-clockwise when its face is viewed from outside, so back-face culling can be added later.
    - Not done: filled triangles (edge functions), z-buffer, back-face culling. The `TODO` is in step 2 of `main.c`.
    - Resource constraint: the frame buffer already uses 300 of the 358 M20K blocks. A full 640x480 z-buffer (about 4.9 Mbit at 16 bits per pixel) won't fit in the remaining 58 blocks (about 1.2 Mbit), so the z-buffer design must account for this.
2. 3D rendering of multiple objects
    - **Status: not started.** There is one hard-coded cube, and its vertex and triangle arrays are local to `main()`.
    - Needed: a list of objects, each with its own mesh and transform, and a z-buffer or depth sort so overlapping objects draw correctly.
2. changing the position of the 3D rendering/direction
    - **Status: partial.** The only translation is a fixed push along z (`CAM_Z = 4`). The cube is always centered on screen.
    - Not done: moving objects in x/y, camera position or direction, and any input that changes these. All values are compile-time constants.
3. making the 3D rendering rotate
    - **Status: partial.** Rotation about Y then X is implemented. The angles are whole steps of a 256-entry sine table (about 1.4 degrees each), currently 24 and 16.
    - Not done: animation. The program renders one fixed frame. Rotating needs a loop that changes the angle and writes a sequence of frames.


Guidelines:
1. C software model must use same precisions as what the VHDL would be in the end, results should be as similar and consider resource constraints
    - **Status: partial.**
    - Done: all geometry math uses Q16.16 fixed point. Multiplies shift right arithmetically, like VHDL `shift_right` on `signed`. The perspective divide is integer division that truncates toward zero. Sin and cos come from a 256-entry table. Tested against double precision: all projected points are within 1 px.
    - Done: `frame.hex` dumps the frame buffer as RGB686, with the same bit layout as `pack686` in `pixel_pkg.vhd`. It has one 5-hex-digit word per line in address order (`row*640 + col`), so the testbench can read it with `hread`.
    - Not done: nothing has been checked against hardware yet. `rasterizer.vhd` is empty and `draw_system_tb.vhd` is a placeholder.
    - Not done: the sine table is computed with `sin()` at startup. It still needs to be exported (for example as a `.mif` file) so the VHDL ROM uses exactly the same values.
    - Not done: resource use hasn't been estimated. Each multiply is 32x32 bits and the divide is 64-bit by 32-bit, both expensive in DSP blocks and logic. Whether Q16.16 is wider than needed hasn't been checked.
    - Minor: `out.ppm` is written at 8 bits per channel, so it doesn't show the 2 bits RGB686 drops from red and blue. This doesn't matter for the current white-on-black output.


Additional later goals after earlier ones work well:
1. sample 2D image, convert to 3D image
    - **Status: not started.** The method hasn't been chosen yet.
2. complete above goals with given 2D image
    - **Status: not started.** Depends on later goal 1.
3. user inputted 2D image, convert to 3D image
    - **Status: not started.** The likely input source is the D8M camera path (`d8m.vhd`, `video_store.vhd`), which the C model doesn't model yet.
4. complete above goals given step 3
    - **Status: not started.** Depends on later goal 3.
