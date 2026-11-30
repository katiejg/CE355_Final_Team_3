# SW-HW Model Status

Tracks the hardware-structured C model in `software/hw_model/` and its
conversion to VHDL. Edit the **Next steps** section at the bottom to say what
to do next.

Last updated: 2026-11-30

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
| Camera input / 2D image → 3D (later goals) | Not started; camera path is `d8m.vhd` → `video_store.vhd` |
| Drawing the cursor or placed points on screen | Hardware only (`overlay.vhd`) |
| Button handling | Hardware only (`cursor_control.vhd`); the model reads a points file instead |
| HDMI output timing | Hardware only (`hdmi.vhd`) |

### Screen size and pixel budget

**Our screen is only 640 × 480 px** (307,200 px). The frame buffer is sized
exactly to that: 300 of the 358 M20K blocks. Anything drawn has to fit in it,
so the largest shape is about 480 px tall.

How much a shape puffs up depends on its stroke width in **pixels**:

    height ≈ INFLATE_K × sqrt(distance to outline in px)  (INFLATE_K = 6)

The outermost ~1.5 grid cells are flattened to close the shape, and that
eats into the distance. Cell size is the smallest power of 2 where
31 × cell ≥ shape span (span ≤ 248 px → 8 px cells, ≤ 496 → 16 px).

Measured peak heights (`./model` prints them), all with 16 px cells:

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
its strokes would need to be several hundred px wide, which doesn't fit on a
640 × 480 screen. A finer grid only recovers the flattened edge (a few px of
height). To make thin shapes look full, the height has to be scaled per shape:
a larger `INFLATE_K`, or height normalised to the shape's thickest point (one
extra divide per shape).

**Related models:** `../graphics_editor/gp3d.c` is Katie's float reference
this model is based on. `../main-3d.c` is the earlier fixed-point wireframe
cube model.

## Running it

From `software/hw_model/`:

| Command | Does |
|---|---|
| `make` | Build `model` |
| `make run` | Render Katie's blob (`points/blob.txt`) to `frames/000.ppm`–`031.ppm` + `frame.hex` |
| `make run POINTS=points/star.txt` | Render another shape: `blob`, `l_shape`, `square`, `circle`, `star`, `letter_a`, `letter_s`, or any file of `x y` lines (max 32) |
| `make view` | Run, then open all frames in Preview (arrow keys step through) |
| `make view POINTS=points/circle.txt` | Same, for another shape |
| `make mif` | Write `sin_rom.mif` (sine ROM contents for Quartus) |
| `make clean` | Delete the build, frames, `frame.hex` and `sin_rom.mif` |
| `./model points/square.txt` | Run directly (`frames/` must exist: `mkdir -p frames`) |

Outputs: `frames/NNN.ppm` to look at; `frame.hex` is frame 0 as RGB686, one
5-hex-digit word per line in address order (`row*640 + col`), for the VHDL
testbench to compare against.

## Module status

| Module (C file) | C model | VHDL entity | Testbench vs C | Notes |
|---|---|---|---|---|
| `config.h` → constants package | ✅ done | ⬜ not started | — | |
| `fixed.h` → fixed-point package + `isqrt` unit | ✅ done | ⬜ not started | ⬜ | `isqrt64` is bit-serial, 1 bit per clock |
| `vertex_buffer.c` → vertex register file | ✅ done | ⬜ not started | ⬜ | Input from `cursor_control.vhd` (`cursor_x`, `cursor_y`, `place`); C reads a points file |
| `stroke.c` → curve generator | ✅ done | ⬜ not started | ⬜ | Exact integer weights, no rounding |
| `inflate.c` → inflate FSM | ✅ done | ⬜ not started | ⬜ | Chamfer distance instead of exact distance |
| `sin_rom.c` → sine ROM | ✅ done | ⬜ not started | ⬜ | `make mif` writes `sin_rom.mif` (256 × 18 bits) |
| `transform.c` → vertex pipeline | ✅ done | ⬜ not started | ⬜ | Needs a divider |
| `tri_setup.c` → triangle setup FSM | ✅ done | ⬜ not started | ⬜ | Needs a divider + `isqrt` |
| `raster.c` → scanline rasterizer | ✅ done | ⬜ not started | ⬜ | One-line z-buffer |
| `framebuffer.c` → existing `bram` | ✅ done | ✅ exists (`bram.vhd`) | ⬜ | Writes `frame.hex` for the testbench |
| `main.c` → top level + control FSM | ✅ done | ⬜ not started | ⬜ | Fixed spin: 32 frames, tilt 16 |

✅ done · 🟨 in progress · ⬜ not started

## Test shapes (`points/`)

| File | Points | Triangles (frame 0) | Result |
|---|---|---|---|
| `blob.txt` | 7 | 1058 | ✅ Katie's blob, matches `gp3d.c` shape |
| `l_shape.txt` | 6 | 679 | ✅ Outline with an inward corner works |
| `square.txt` | 8 | 871 | ✅ Corners slightly rounded by the curve |
| `circle.txt` | 16 | 962 | ✅ |
| `star.txt` | 10 | 324 | 🟨 Arms ~1 cell wide, so they render flat and thin |
| `letter_a.txt` | 15 | 536 | 🟨 Readable, hole stays open (outline uses a zero-width slit). Strokes ~4 cells wide, so barely inflated; small nub below the crossbar where the curve bulges at the slit |
| `letter_s.txt` | 12 | 780 | 🟨 Readable. Same thin-stroke flatness as the A |

Run one: `make run POINTS=points/star.txt`, then `make view` to see the frames.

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

- **Blocky edges.** The 32 × 32 grid gives 16 px cells for a shape ~300 px
  wide, so outlines look stair-stepped.
- **Thin parts go flat.** Anything narrower than ~2 cells (star arms) has no
  room to inflate, and letter strokes (~4 cells) barely puff up. A finer grid
  (decision 1), or a bigger `INFLATE_K` for thin shapes, would help.
- **Holes need a slit.** One outline can't enclose a hole; shapes like A trace
  in and out along a zero-width slit. The smoothing curve can leave a small
  nub where the slit meets the outside.
- **No user control yet.** Rotation is a fixed spin; position is where the
  shape was drawn.
- **Not checked against `gp3d.c` numerically.** Only compared by eye.

## Open decisions

| # | Decision | Options | Current choice |
|---|---|---|---|
| 1 | Grid resolution | 32 × 32 / 64 × 64 (4× triangles and memory) | 32 × 32 |
| 2 | Projection | Perspective (needs divider) / orthographic like `gp3d.c` | Perspective |
| 3 | Precision | Q16.16 / narrower to fit 18 × 19 or 27 × 27 DSP modes | Q16.16 |
| 4 | Divider | One shared (64 / 32-bit) for `transform` + `tri_setup` / separate | Not decided |
| 5 | Raster speed | Scan all triangles per line (~5 ms for the blob, ~18 ms worst case) / sort triangles into line bands | Scan all |
| 6 | Tearing | Draw during vertical blanking only / accept tearing | Not decided |
| 7 | Frame buffer writer | Renderer only / mux with camera | Not decided |
| 8 | User control | Fixed spin / keys set rotation and position | Fixed spin |
| 9 | Color | Fixed / user picks from a table / per-vertex / from camera image | Fixed orange |
| 10 | Shading | Flat per triangle / smooth (per-vertex, interpolated) / none | Flat |

## Next steps

Write what you want done next here, in priority order:

- [ ]
- [ ]
- [ ]
