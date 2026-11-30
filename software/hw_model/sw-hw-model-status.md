# SW-HW Model Status

Tracks the hardware-structured C model in `software/hw_model/` and its
conversion to VHDL. Edit the **Next steps** section at the bottom to say what
to do next.

Last updated: 2026-11-30

## Summary

- **C model:** complete for one shape. Points → curve → inflate → spin →
  filled, shaded frames. All integer / Q16.16.
- **VHDL:** none of the new modules started. On the hardware side,
  `cursor_control.vhd` exists but isn't wired into `draw_system` yet, and
  `draw_system_tb.vhd` is a placeholder.
- **Memory:** fits after switching to slim triangle entries + group boxes:
  ~43 of the 58 M20K blocks left after the frame buffer (was ~65). See
  [Memory budget](#memory-budget-estimate).
- **Biggest remaining risk:** frame time for big shapes (~19 ms with an
  iterative divider vs a 16.7 ms frame; decision 4).

**Update (VHDL work started):** shading now uses unit normals computed once
per shape (`normals.c`), so per-frame setup needs no square root or shade
divide (VHDL status, Q21); shading differs from before by at most 1–2 levels
of 255. The vertex store no longer keeps Q4 positions (~52 bits per vertex).
`make dump` writes every stage's output for the VHDL testbenches. The VHDL
itself is tracked in `vhdl/3d-render-vhdl-status.md`.

## Projected latencies and memory usage

Before vs after switching to slim triangle entries + group boxes. Estimates:
memory from bit widths; drawing time from operation counts in the C model
(100 MHz, 1 clock per check, 3 clocks per corner lookup, pixel filling not
included); transform and setup from divide counts at an assumed 64 clocks
per divide. Not yet checked in VHDL simulation.

| | Before | After |
|---|---|---|
| **Memory (M20K, 58 free)** | ~65 ❌ | ~43 ✅ |
| Triangle RAM | ~46 | ~24 |
| Everything else | ~19 | ~19 |
| **Drawing time, blob** | 5.1 ms | 2.2 ms |
| **Drawing time, biggest square** | 16.1 ms | 8.0 ms |
| **Frame time, blob** (16.7 ms budget) | 8.3 ms ✅ | 5.4 ms ✅ |
| **Frame time, biggest square** | 26.2 ms ❌ | 18.1 ms ❌ (~9 ms ✅ with a pipelined divider) |

Details: [Memory budget](#memory-budget-estimate),
[Per-frame time budget](#per-frame-time-budget-estimate).

## Scope

**This model covers:** one shape at a time, built from up to 32 points the
user places. The pipeline smooths the points into a curve, inflates the
outline into a pillow-shaped 3D mesh, spins it in place, and draws it as
filled, shaded triangles into the 640 × 480 RGB686 frame buffer. Every module
is integer or Q16.16 fixed point and maps to one future VHDL entity.

**Out of scope for this model:**

| Not covered | Where it lives / status |
|---|---|
| Multiple objects at once | Only in `software/main-3d.c` (wireframe cubes) |
| Shapes with holes (A, O, B...) as a real second outline | Only one outline per shape; holes work through a zero-width slit (see `points/letter_a.txt`) |
| Moving the shape, or rotating it from user input | Not started (decision 8) |
| Camera input / 2D image → 3D (later goals) | Not started; camera path is `d8m.vhd` → `video_store.vhd` → `bram` |
| Button handling | `cursor_control.vhd` (written, **not instantiated** in `draw_system`); the model reads a points file instead |
| Drawing the cursor or placed points on screen | **Not built anywhere.** `overlay.vhd` is still the Lab 5 filter bank (entity `filters`) |
| HDMI output timing | Hardware only (`hdmi.vhd`) |

**Related models:** `../graphics_editor/gp3d.c` is Katie's float reference
this model is based on. `../main-3d.c` is the earlier fixed-point wireframe
cube model.

### Screen size and pixel budget

**Our screen is only 640 × 480 px** (307,200 px). The frame buffer is sized
exactly to that: 300 of the 358 M20K blocks. Anything drawn has to fit in it,
so the largest shape is about 480 px tall.

How much a shape puffs up depends on its width in **pixels**:

    height ≈ INFLATE_K × sqrt(distance to outline in px)  (INFLATE_K = 6)

Vertices within ~1.5 grid cells of the outline are flattened to height 0 so
the front and back surfaces meet; that eats into the distance. Cell size is
the smallest power of 2 where 31 × cell ≥ the shape's larger side:

| Shape span | ≤ 31 | ≤ 62 | ≤ 124 | ≤ 248 | ≤ 496 | > 496 |
|---|---|---|---|---|---|---|
| Cell size | 1 px | 2 px | 4 px | 8 px | 16 px | 32 px |

Measured peak heights (`./model` prints them); all test shapes land on 16 px
cells:

| Shape | Size on screen | Thickest part | Peak height |
|---|---|---|---|
| `blob` | ~300 × 315 px | whole body | 69 px |
| `circle` | 300 × 300 px | whole body | 65 px |
| `square` | 240 × 240 px | whole body | 61 px |
| `l_shape` | 240 × 280 px | ~100 px arms | 44 px |
| `star` | ~324 × 308 px | centre | 41 px |
| `letter_a` | 300 × 320 px | ~64 px strokes, thicker at joins | 29 px |
| `letter_s` | 240 × 320 px | ~64 px strokes, thicker at corners | 29 px |

Since height grows with the square root of the distance, doubling a stroke's
width gives only ~1.4× the height. For a letter to puff like the blob (~69 px),
its strokes would need to be ~300 px wide, which doesn't fit on a 640 × 480
screen. A finer grid only recovers the flattened edge (a few px of height).
To make thin shapes look full, the height has to be scaled per shape: a larger
`INFLATE_K`, or height normalised to the shape's thickest point (one extra
divide per shape).

## Running it

From `software/hw_model/`:

| Command | Does |
|---|---|
| `make` | Build `model` |
| `make run` | Render Katie's blob (`points/blob.txt`) to `frames/000.ppm`–`031.ppm` + `frame.hex` |
| `make run POINTS=points/star.txt` | Render another shape: `blob`, `l_shape`, `square`, `circle`, `star`, `letter_a`, `letter_s`, or any file of `x y` lines (max 32; extras are ignored with a warning) |
| `make view` | Run, then open all frames in Preview (arrow keys step through) |
| `make view POINTS=points/circle.txt` | Same, for another shape |
| `make mif` | Write `sin_rom.mif` (sine ROM contents for Quartus) |
| `make clean` | Delete the build, frames, `frame.hex` and `sin_rom.mif` |
| `./model points/square.txt` | Run directly (`frames/` must exist: `mkdir -p frames`) |

Outputs:
- **Terminal:** point count, outline length, cell size, vertices inside,
  peak height, and frame 0's triangle count.
- **`frames/NNN.ppm`:** to look at. Colors go through RGB686, as on the real
  display.
- **`frame.hex`:** frame 0 as RGB686, one 5-hex-digit word per line in
  address order (`row*640 + col`), for the VHDL testbench to compare against.

## Module status

| Module (C file) | C model | VHDL entity | Testbench vs C | Notes |
|---|---|---|---|---|
| `config.h` → constants package | ✅ done | ⬜ not started | — | |
| `fixed.h` → fixed-point package + `isqrt` unit | ✅ done | ⬜ not started | ⬜ | `isqrt64`: 32 iterations, 1 result bit each |
| `vertex_buffer.c` → vertex register file | ✅ done | ⬜ not started | ⬜ | Fed by `cursor_control.vhd` (`cursor_x`, `cursor_y`, `place`) once that's wired in; C reads a points file |
| `stroke.c` → curve generator | ✅ done | ⬜ not started | ⬜ | Exact integer weights; only the final shift rounds (down) |
| `inflate.c` → inflate FSM | ✅ done | ⬜ not started | ⬜ | Chamfer distance instead of exact distance |
| `sin_rom.c` → sine ROM | ✅ done | ⬜ not started | ⬜ | `make mif` writes `sin_rom.mif` (256 × 18 bits) |
| `transform.c` → vertex pipeline | ✅ done | ⬜ not started | ⬜ | 6 multiplies + 2 divides per vertex |
| `tri_setup.c` → triangle setup FSM | ✅ done | ⬜ not started | ⬜ | 3 divides + 1 `isqrt` per triangle. Writes slim entries (13-bit cell ID, line range, 32-bit slopes, colour) + 62 group boxes |
| `raster.c` → scanline rasterizer | ✅ done | ⬜ not started | ⬜ | One-line z-buffer. Per line: check group boxes → triangle line ranges → read 3 corners from the vertex store by cell ID |
| `framebuffer.c` → existing `bram` | ✅ done | ✅ exists (`bram.vhd`) | ⬜ | Today `bram` is written only by the camera (decision 7) |
| `main.c` → top level + control FSM | ✅ done | ⬜ not started | ⬜ | Fixed spin: 32 frames, tilt 16 steps (~22°) |

✅ done · 🟨 in progress · ⬜ not started

There's no VHDL testbench yet: `draw_system_tb.vhd` is a 6-line placeholder.
`frame.hex` is ready for one to read.

## Test shapes (`points/`)

| File | Points | Triangles (frame 0) | Result |
|---|---|---|---|
| `blob.txt` | 7 | 1058 | ✅ Same input points as `gp3d.c` (scaled to px); looks similar by eye, not compared numerically |
| `l_shape.txt` | 6 | 679 | ✅ Outline with an inward corner works |
| `square.txt` | 8 | 871 | ✅ Corners slightly rounded by the curve |
| `circle.txt` | 16 | 962 | ✅ |
| `star.txt` | 10 | 324 | 🟨 Arms taper to points, so the outer ends are under ~2 cells wide and render as flat strips |
| `letter_a.txt` | 15 | 536 | 🟨 Readable, hole stays open (zero-width slit). Strokes ~4 cells wide, so only 29 px tall; small nub below the crossbar where the curve bulges at the slit |
| `letter_s.txt` | 12 | 780 | 🟨 Readable. Same thin-stroke flatness as the A |

These test shapes peak at 1058 triangles, but they all happen to sit just
past a cell-size step. 32-point circles and squares sized to fill the grid
reach 2490–3309 (see [Memory budget](#memory-budget-estimate)).

## Memory budget (estimate)

Available: **58 M20K** (358 on the device − 300 for the frame buffer). An
M20K holds 20 kbit, at most 40 bits wide (512 deep). Bit widths below are
estimates; the VHDL widths aren't chosen yet (decision 11).

| Storage | Module | Size | ≈ M20K |
|---|---|---|---|
| Vertex buffer | `vertex_buffer` | 32 × 20 bits | 0 (registers) |
| Outline | `stroke` | 256 × 22 bits | 1 |
| Inside + distance + height grid | `inflate` | 1024 × ~32 bits | 2 |
| Sine ROM | `sin_rom` | 256 × 18 bits | 1 |
| Projected vertices (front + back) | `transform` | 2048 × ~100 bits | ~12 |
| Triangle RAM, slim + y-range entries, 3844 | `tri_setup` | 3844 × ~115 bits | ~24 |
| Group boxes | `tri_setup` | 62 × ~42 bits | 0 (registers) |
| Line z-buffer + line colour buffer | `raster` | 640 × 32 + 640 × 20 bits | 2–3 |
| **Total** | | | **~43 of 58** ✅ |

**Implemented in the C model** (slim entries + group boxes). With full
222-bit entries the triangle RAM alone was ~46 M20K and the total ~65, over
budget. The tables below are why the slim design was chosen.

How many triangles a shape really needs (measured, 32 points): the count
depends on how well the shape fills the 32 × 32 grid, not on how many points
were placed. A shape just under 31 cells wide (248 px, 496 px…) fills the grid;
slightly wider, it jumps to 2× cells and covers ~¼ as many.

| 32-point shape | Cell | Triangles |
|---|---|---|
| Circle 300 px | 16 px | 962 |
| Circle 470 px | 16 px | 2490 |
| Circle 246 px | 8 px | 2683 |
| Square 240 px / 470 px | 8 / 16 px | **3309** |

Practical ceiling: ~3300–3600 (a square). 3844 needs every grid point inside,
which can't happen.

**What a triangle entry holds.** Widths are what each field needs in
hardware, not the C struct (48 bytes, padded):

| Field | Purpose | Full entry | Slim + y-range |
|---|---|---|---|
| `xmin`, `xmax` | Columns to scan | 20 | — (min/max of corners) |
| `ymin`, `ymax` | Lines the triangle touches; 1-clock reject | 20 (18 needed) | 18 |
| 6 corner coordinates | Inside test | 66 (72 if 12-bit) | — (read from vertex store) |
| `z0` | Depth at corner 0 | 32 | — (read from vertex store) |
| Cell ID: layer 1, col 5, row 5, half 1, flip 1 | Which grid cell / half; flip = corners 1 and 2 swapped for counter-clockwise winding | — | 13 |
| `dzdx`, `dzdy` | Depth slopes (each needs a divide, so stored) | 64 (Q16.16) | 48 (Q8.16, ±128; steeper saturate) |
| `color` | Shaded RGB686 | 20 | 20 |
| **Total** | | **~222** | **~99** |

**Update:** the VHDL design chose 32-bit Q16.16 slopes (VHDL status, Q7), so
the chosen entry is **~115 bits**: 12 × 2 = ~24 M20K, total ~43 of 58. With
32-bit slopes the output is bit-identical to the original model.

Without the y-range (pure slim, ~81 bits), `raster` has to fetch all 3
corners before it can tell whether a triangle touches the line: ~4× the raster
time (worst case ~70 ms). Keeping `ymin`/`ymax` keeps the 1-clock reject, so
only triangles on the line pay for the fetch.

Measured extra raster time for slim + y-range (worst frame of 32; 100 MHz;
3 clocks to fetch 3 corners from a single-port vertex store, 2 if dual-port):

| Shape | Triangles | Raster now | Extra (3 clk) | Extra (2 clk) |
|---|---|---|---|---|
| `blob` | 1058 | 5.1 ms | +0.69 ms (+14%) | +0.46 ms |
| `letter_a` | 535 | 2.6 ms | +0.36 ms (+14%) | +0.24 ms |
| circle 246 px | 2698 | 13.0 ms | +0.79 ms (+6%) | +0.53 ms |
| circle 470 px | 2488 | 11.9 ms | +1.69 ms (+14%) | +1.12 ms |
| square 240 px | 3325 | 16.0 ms | +1.15 ms (+7%) | +0.77 ms |
| square 470 px | 3358 | 16.1 ms | +1.73 ms (+11%) | +1.15 ms |

"Raster now" counts only the 1-clock check of every triangle on every line;
pixel filling is extra and the same for both entry types. The slim-entry
cost is at most ~1.7 ms. The bigger problem is that checking every triangle
on every line already takes ~16 ms for big shapes (decision 5).

**Options, in whole M20K blocks** (2048 deep × 10 bits each; 3600 entries =
2 blocks deep):

| Option | Entry | M20K | Total with other stores (~19) | Fits in 58? |
|---|---|---|---|---|
| Full, 3600 entries | 222 bits | 23 × 2 = 46 | ~65 | No (same as 3844: depth rounds up) |
| Full, capped at 2048 | 222 bits | 23 × 1 = 23 | ~42 | Yes, but shapes near a grid size (2490–3309 triangles) lose triangles |
| Slim, 3600 | 81 bits | 9 × 2 = 18 | ~37 | Yes, but raster ~4× slower |
| **Slim + y-range, 3600 (recommended)** | 99 bits | 10 × 2 = 20 | **~39** | **Yes, +6–14% raster time (≤ 1.7 ms, measured)** |
- **Narrow depth to 16–24 bits** in the vertex store and triangle RAM.
- **Use MLABs or registers** for the small stores (outline, sine ROM, line
  buffers).

## Per-frame time budget (estimate)

Assumes the 100 MHz system clock (`VIDEO_PLL` `outclk_1`), one operation
per clock, and one iterative divider at ~64 clocks per divide. One frame at
60 Hz is 16.7 ms.

| Stage | Work (blob / worst case) | Time (blob / worst case) |
|---|---|---|
| `transform` | 608 vertices (304 × front + back) × 2 divides / 2048 × 2 | ~0.8 ms / ~2.6 ms |
| `tri_setup` | 1058 triangles × (3 divides + `isqrt`) / 3844 × the same | ~2.4 ms / ~8.6 ms |
| `raster` | 480 lines × every triangle / 480 × 3844, plus pixel work | ~5 ms / ~18.5 ms |
| **Total** | | **~8 ms / ~30 ms** |

### Group boxes (fix for raster speed, decision 5)

Triangles are created in grid order, so every triangle from one cell row on
one surface sits next to the others in the triangle RAM. Give each such
group one box: **62 groups** (31 cell rows × front/back), each storing
`ymin`, `ymax`, first and last triangle index (~42 bits; ~2.6 kbit total, fits
in registers). `tri_setup` fills them in as it emits triangles, at no extra
time. Per screen line, `raster` checks the 62 boxes, then only the triangles
inside boxes that touch the line.

Measured raster time (worst frame of 32, 100 MHz, check pass only):

| Shape | Triangles | Now | Slim + y-range | **Slim + y-range + groups** | Groups, no per-triangle y-range |
|---|---|---|---|---|---|
| `blob` | 1060 | 5.1 ms | 5.8 ms | **2.2 ms** | 3.9 ms |
| `letter_a` | 536 | 2.6 ms | 2.9 ms | **1.1 ms** | 1.5 ms |
| `letter_s` | 780 | 3.7 ms | 4.3 ms | **1.6 ms** | 2.5 ms |
| circle 246 px | 2702 | 13.0 ms | 13.7 ms | **3.5 ms** | 7.1 ms |
| circle 470 px | 2496 | 12.0 ms | 13.6 ms | **6.2 ms** | 13.1 ms |
| square 240 px | 3357 | 16.1 ms | 17.1 ms | **4.7 ms** | 10.1 ms |
| square 470 px | 3358 | 16.1 ms | 17.8 ms | **8.0 ms** | 17.1 ms |

Groups only help with the per-triangle y-range kept (last column). Gains are
smaller for big shapes because the 22° tilt and the puffing make each
group's box taller than one cell row on screen, so several boxes overlap each
line. Frame totals with groups: blob ≈ 5.4 ms ✅; square 470 px ≈ 19 ms ❌,
≈ 11 ms ✅ with a pipelined divider (decision 4).

The blob fits in one frame; without group boxes, the worst case doesn't. `stroke` and `inflate`
only run when the points change, so they're not in the per-frame budget.
A pipelined divider (one result per clock) would cut `transform` and
`tri_setup` to well under 1 ms; sorting triangles into line bands would cut
`raster` (decision 5).

## Color

| Aspect | Current | Where |
|---|---|---|
| Shape color | One fixed color, `OBJ_COLOR = 0xE0A040` (Katie's orange) | `config.h` |
| Background | Fixed, `BG_COLOR = 0x202028` | `config.h` |
| Shading | Flat per triangle: 25% ambient + 75% diffuse, light direction (0.3, 0.5, −0.8), lit the same from both sides | `tri_setup.c` |
| Shade math | 8-bit shade × 8-bit channel, `>> 8` | `tri_setup.c` |
| Pixel format | RGB888 packed to RGB686, same layout as `pixel_pkg.vhd`; PPM preview shows the loss | `framebuffer.c` |

**Not considered yet:**
- **User-chosen color:** for example, keys cycling through a small color table.
- **Per-vertex color / smooth shading:** shading blended across each triangle
  needs 3 more interpolated values per pixel in `raster`.
- **Color per object:** only matters once multiple objects are in scope.
- **Color from the camera image:** for the later 2D-image goals, the color
  could be sampled from the frame buffer at each grid point.
- **Banding:** red and blue have only 6 bits, so smooth shading may show
  visible steps.

## Known issues

- **Worst-case frame time over 16.7 ms** with an iterative divider (~19 ms
  for a 470 px square; ~11 ms with a pipelined divider).
- **Resolved: 24-bit slopes changed a few pixels** (up to 16 px per frame).
  Slopes are now 32-bit; all 11 test shapes are bit-identical to the
  original model.
- **Blocky edges.** The 32 × 32 grid gives 16 px cells for a shape ~300 px
  wide, so outlines look stair-stepped.
- **Thin parts go flat.** Anything narrower than ~2 cells (star tips) has no
  room to inflate, and letter strokes (~4 cells) only reach ~29 px tall.
- **Holes need a slit.** One outline can't enclose a hole; shapes like A trace
  in and out along a zero-width slit. The smoothing curve can leave a small
  nub where the slit meets the outside.
- **Rotated shapes can look wider than drawn.** Perspective enlarges the parts
  that turn toward the camera (up to ~13% wider, around 28° of turn, for a
  480 px shape), so a shape drawn
  near the screen edge can be clipped while it spins.
- **No user control yet.** Rotation is a fixed spin; position is where the
  shape was drawn.
- **Not checked against `gp3d.c` numerically.** Only compared by eye.

## Open decisions

| # | Decision | Options | Current choice |
|---|---|---|---|
| 1 | Grid resolution | 32 × 32 / 64 × 64 (4× triangles and memory, which doesn't fit) | 32 × 32 |
| 2 | Projection | Perspective (needs divider) / orthographic like `gp3d.c` | Perspective |
| 3 | Precision | Q16.16 / narrower to fit 18 × 19 or 27 × 27 DSP modes | Q16.16 |
| 4 | Divider | One iterative, shared by `transform` + `tri_setup` / pipelined (faster, more logic) | Not decided |
| 5 | Raster speed | Scan all triangles per line / group boxes per cell row (2–3.5× faster, measured) | ✅ Group boxes (in C model) |
| 6 | Tearing | Draw during vertical blanking only / accept tearing | Not decided |
| 7 | Frame buffer writer | Renderer only / mux with camera | Not decided |
| 8 | User control | Fixed spin / keys set rotation and position | Fixed spin |
| 9 | Color | Fixed / user picks from a table / per-vertex / from camera image | Fixed orange |
| 10 | Shading | Flat per triangle / smooth (per-vertex, interpolated) / none | Flat |
| 11 | Triangle RAM size and bit widths | Full entries (doesn't fit) / 2048 cap (drops triangles) / slim (fits, raster 4× slower) / slim + y-range (fits, +6–14% raster time) | ✅ Slim + y-range, 32-bit slopes (~115 bits/entry, ~24 M20K; in C model) |
| 12 | Height scaling | Fixed `INFLATE_K` / normalise each shape to a set peak height | Fixed `INFLATE_K = 6` |

## Next steps

Write what you want done next here, in priority order:

- [ ]
- [ ]
- [ ]
