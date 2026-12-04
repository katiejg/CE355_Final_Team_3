# Verification

## Strategy

We first wrote the whole renderer as a C program, then wrote the VHDL to match it. The C program
(`software/hw_model/`) is a **bit-accurate model** of the hardware: it has one C file per future
VHDL entity, it uses the same Q16.16 fixed-point maths, and its arrays are the same size as the
hardware RAMs. Because of this, every VHDL block can be checked against the C model exactly. We
do not allow a tolerance: every RAM word and every displayed pixel must be identical.

Our verification has three layers:

1. **Block tests.** Each testbench drives one stage of the pipeline with the C model's input for
   that stage. It then dumps the stage's output RAMs as text, in the same format the C model uses.
2. **End-to-end tests.** These run the whole renderer, and then the whole system. The testbench
   generates real HDMI timing and saves each displayed frame as a PPM image.
3. **A self-checking test** for the cursor, which has no C equivalent.

The testbenches only **write** results; they do not check anything. All checking happens
afterwards in `sim/compare.py`. We split the work this way because our ModelSim machine had no C
compiler and our laptops had no ModelSim. As a result, the expected data never has to sit on the
simulation machine, and a single script decides pass or fail for every test.

```
points.hex ─▶ C model ──────────────▶ expected: grid, normals, verts, tris, groups, obj pixels
                                                         │
points.hex ─▶ VHDL testbench (ModelSim) ─▶ actual ───────┴─▶ compare.py ─▶ OK / first mismatches
                                                                        + diff image
```

## Testbenches

`tb_shape_builder` loads a shape's points into `shape_builder`, along with the divider and square root, and runs the build. It writes the height grid and the unit normals so that we can check the outline curve, the inside test, the inflation and the normals against the C model. `tb_frame_setup` loads the C model's grid and normals into RAM models and runs `frame_setup` for one rotation angle, which we repeat for 5 angles. It writes the rotated vertices, the triangle list and the group boxes, which checks the sine ROM, the perspective divide and the triangle setup, and it reports the setup time against the vertical-blanking budget. `tb_render3d` runs the whole renderer under real HDMI timing, with a fake camera whose pixel colour is its own frame-buffer address. It saves the displayed frames as images and measures the slowest scanline against its 3,200-clock deadline, so any wrong pixel, camera misalignment or late line is caught. `tb_image_processor` tests the whole system the way a user would: it writes a camera frame through `video_store`, presses the arrow keys to walk the cursor to each point, presses place, and then presses done. It saves the displayed frames and compares them, including the cursor crosshair and the point dots, with the image the C model predicts. `tb_cursor_control` is a self-checking test of debouncing, hold-to-repeat, the screen edges and the place input, because the cursor has no C equivalent. It runs 24 checks against answers it computes itself, and it ends its log with PASS or FAIL.

## Input data and the reference model

**Test shapes.** We used eight point lists (`software/hw_model/points/`), each chosen to stress a
different part of the pipeline:

| Shape | Points | Triangles (frame 0) | Why it is in the set |
|---|---|---|---|
| `blob` | 7 | 1,058 | The reference shape from our original float prototype, `gp3d.c`. |
| `blob8` | 7 | 1,066 | The same blob with each point rounded to a multiple of 8 px. The cursor starts at (320, 240) and moves 8 px per key press, so it can only reach such points. The full-system test places points by pressing keys, so it needs this version. It has the most triangles. |
| `circle` | 16 | 962 | The most points; it has the longest build time. |
| `l_shape` | 6 | 679 | Has a concave (inward) corner. |
| `square` | 8 | 871 | Straight edges and sharp corners. |
| `star` | 10 | 324 | Thin arms narrower than 2 grid cells, which collapse to flat strips. |
| `letter_a` | 15 | 536 | A hole held open by a zero-width slit, and thin strokes. |
| `letter_s` | 12 | 780 | Thin strokes that curve in both directions. |

**Reference model.** `make dump` runs the C model on each shape. For every pipeline stage, it
writes the stage's RAM contents as hex text, one RAM word per line in address order. The formats
are given in `software/hw_model/dump.h`.

- The C model is a separate implementation, written before the VHDL. It was derived from Katie's
  floating-point prototype (`software/graphics_editor/gp3d.c`). We checked its fixed-point maths
  against double precision: every projected vertex is within 1 px.
- The plain-VHDL divider and square root (`div_pipe`, `sqrt_pipe`) were checked separately. A
  Python model of each was compared with the C functions over 300,000 random inputs, and all
  results were identical.
- The C model also checks the width of every intermediate value and stops if a value would
  overflow the VHDL bit width we chose (`CHECK_SBITS` / `CHECK_UBITS`). So any rounding or
  overflow behaviour the VHDL must reproduce is pinned down in the model.
- For the image tests, `compare.py` builds the expected frame itself. It takes the C model's
  object pixels (`obj_fNN.hex`), fills in the camera test pattern everywhere else, and for the
  system test adds the cursor crosshair and the 3 × 3 point dots on top.

## Results

### Block-level: every RAM word matches

All 8 shapes were run at 5 rotation angles: frames 0, 4, 8, 12 and 16, which are 0°, 45°, 90°
(side view), 135° and 180° (back). These runs used the final RTL (Dec 1).

| Shape | grid | normals | verts (5 frames) | tris (5 frames) | groups (5 frames) |
|---|---|---|---|---|---|
| blob | ✅ | ✅ | ✅ | ✅ | ✅ |
| blob8 | ✅ | ✅ | ✅ | ✅ | ✅ |
| circle | ✅ | ✅ | ✅ | ✅ | ✅ |
| l_shape | ✅ | ✅ | ✅ | ✅ | ✅ |
| letter_a | ✅ | ✅ | ✅ | ✅ | ✅ |
| letter_s | ✅ | ✅ | ✅ | ✅ | ✅ |
| square | ✅ | ✅ | ✅ | ✅ | ✅ |
| star | ✅ | ✅ | ✅ | ✅ | ✅ |

In total, **136 files and 140,066 RAM words matched exactly, with 0 mismatches.**

### System-level: every pixel matches

`tb_image_processor` placed the 7 blob8 points by pressing the keys. It then pressed done and
saved the first frame after the build (0°) and frame 4 (45°). In both frames, **all 307,200
pixels match the expected image.** That covers 63,900 and 49,385 object pixels respectively, plus
every camera pixel, the crosshair, and the point dots. No line missed its deadline (`missed = 0`).

![Frame 0: expected vs VHDL vs diff](assets/verification/system_f00_compare.png)

*Figure 1. Full-system simulation, frame 0 (cropped to the object). The left panel is the image
the C model predicts. The middle panel is the image the VHDL produced. The right panel is the
difference: the VHDL frame dimmed, with wrong pixels shown in red (wrong where the object should
be) or yellow (object drawn where the camera should be). There are no red or yellow pixels. The
striped background is the camera test pattern, in which each pixel's colour is its own
frame-buffer address. This means a one-pixel misalignment between the camera and the overlay
would fail the comparison.*

![Frame 4: expected vs VHDL vs diff](assets/verification/system_f04_compare.png)

*Figure 2. The same comparison for frame 4 (rotated 45°). This frame also includes the cursor
crosshair, left on the last placed point, and the red point dots.*

### Timing measured in simulation

The testbenches also measure each stage's cycle count against its real-time budget at 100 MHz.
Build times come from `tb_shape_builder`, setup times are the worst of the 5 frames from
`tb_frame_setup`, and line times come from the line-timing monitor in `tb_render3d`. The line times were measured
on Dec 1 in a `tb_render3d` run against an earlier version of the RTL. The final-RTL system run
of blob8 also reported no missed lines.

| Shape | Build, once per shape (clocks) | Worst frame setup (of 144,000) | Worst scanline (of 3,200) | Missed lines |
|---|---|---|---|---|
| blob | 134,278 | 45,986 (32%) | 2,518 (79%) | 0 |
| circle | 203,694 | 44,130 (31%) | **2,574 (80%)** | 0 |
| l_shape | 108,772 | 38,772 (27%) | 2,456 (77%) | 0 |
| letter_a | 177,004 | 36,210 (25%) | 2,006 (63%) | 0 |
| letter_s | 163,818 | 40,918 (28%) | 2,459 (77%) | 0 |
| square | 133,660 | 42,364 (29%) | 2,299 (72%) | 0 |
| star | 125,678 | 32,062 (22%) | 1,831 (57%) | 0 |

![Timing margin](assets/verification/timing_margin.png)

*Figure 3. Each stage's share of its real-time budget. The worst scanline uses 80% of a line
period, and per-frame setup uses at most a third of vertical blanking. The longest build (circle)
takes 2.0 ms and happens only once, when the user presses done.*

### Waveforms

> **TODO: screenshots.** Run in the ModelSim GUI from `sim/`; the wave layout loads automatically
> (`sim/wave_<tb>.do`). Save each figure as `assets/verification/wave_N.png`.

![Waveform 1](assets/verification/wave_1.png)

*Figure 4. Debounce and hold-to-repeat in `cursor_control` (`tb_cursor_control`, tests 3 and 4).
A 2-clock glitch on the right key never reaches `stable`, so the cursor does not move. A real
press is accepted after the debounce count, and `cursor_x` steps by 8 at once. While the key is
held, the FSM waits for `HOLD_DELAY` and then steps again every `REPEAT` until the key is
released. (The times are shortened for simulation: debounce 4, hold 200, repeat 50 clocks.)*

![Waveform 2](assets/verification/wave_2.png)

*Figure 5. Racing the beam: two line periods of `tb_render3d` (3,200 clocks = 32 µs each). At
each `line_start`, the line renderer draws line y + 1 into one line buffer (`rsel`) while the
display reads line y from the other (`disp_sel`). `busy` drops well before the next
`line_start`, which is the margin shown in Figure 3, and `missed` stays low.*

![Waveform 3](assets/verification/wave_3.png)

*Figure 6. Per-frame setup in vertical blanking. When `frame_sync` rises, `render_ctrl` moves
from `S_WAIT_VB` to `S_SETUP` and pulses `fs_start`. `fs_done` arrives about 46,000 clocks
later, and `line0` then draws line 0, all before `frame_sync` falls and the next frame is
displayed. The rotation angle `ry` advances by one step per frame.*

## Corner cases tested

**Geometry and rendering**
- **Concave outline, sharp tips, a hole, and thin strokes**: `l_shape`, `star`, `letter_a` and
  `letter_s` (see the shape table above).
- **Side view (90°, frame 8)**: many triangles are edge-on and cover zero or one pixel, which
  tests the span and edge rules in the line renderer.
- **Back view (180°, frame 16)**: the triangle winding is reversed.
- **Last pixel of a line (x = 639)**: the point where the line buffers swap (see the bugs below).
- **Empty triangle groups**: groups with a count of 0 must not draw anything. The `first` field
  of an empty group is ignored in the comparison because it has no meaning.
- **Never-written RAM words**: normals for edge cells (i or j = 31) have no triangles. The
  comparison skips them, but any other undefined (`X`) bit counts as a mismatch.
- **Frame-buffer alignment**: every camera pixel has a unique colour, so a one-pixel or one-line
  shift between the camera read and the overlay would fail.
- **Real-time deadlines**: the worst line and worst setup time are measured for every shape and
  angle, and the sticky `missed` flag is checked.

**User input (`tb_cursor_control`, all 24 checks pass)**
1. After reset, the cursor is at (320, 240) and there is no place pulse.
2. One short press in each direction moves the cursor exactly 8 px.
3. A glitch shorter than the debounce time is ignored.
4. Holding a key gives one move, a wait of `HOLD_DELAY`, then a repeat every `REPEAT`. Nothing
   moves after release.
5. A second direction pressed while one is held is ignored.
6. The cursor stops at x = 0 and 639 and at y = 0 and 479 on all four sides, and can move back
   from the edge.
7. Place used as a short button press gives exactly one pulse.
8. Place used as a switch held down for a long time gives exactly one pulse when flipped down,
   none when flipped up, and no cursor movement.
9. If the switch is left down through reset, one stray place pulse follows the reset. This is
   documented behaviour (keep SW0 up when pressing reset).

**Not tested in simulation**: shapes with fewer than 3 points (the build is blocked by
`point_list`), and a full set of 32 points.

## Bugs found by simulation

| # | Symptom in simulation | Cause | Fix |
|---|---|---|---|
| 1 | In the first full `tb_render3d` run, `missed` went high. On blob at frame 4, the worst line took **3,856 clocks against a 3,200 budget, and 113 lines were late**; those lines showed camera pixels where the object should have been. | The line renderer spent 2 clocks per pixel, scanned each triangle's whole bounding span, and took several clocks to reject each triangle that did not touch the line. | Pixels now take 1 clock (the depth test and write became a second pipeline stage). The span stops at the triangle's right edge, and a triangle is rejected in 1 clock. The worst line dropped to 2,387 clocks, and the output pixels are unchanged. |
| 2 | The image diff showed wrong pixels in the **last column (x = 639)** only. | The ping-pong line buffers swapped one pixel early, so pixel 639 was read from the buffer being drawn for the next line. | The buffer select now changes after the last pixel is read. |
| 3 | After we converted the FSMs to the two-process style, ModelSim stopped with **range errors** in the triangle and vertex collectors. | In the combinational process, a counter's next value briefly reached one past its declared range during a delta cycle, even though that value was never registered. | Each collector counter's range was widened by one count. |
| 4 | `tb_cursor_control` test 9: when switch 0 is left down through reset, **one stray place pulse** occurs after reset. | After reset, the debouncer starts from "not pressed", so a switch already down looks like a new press. | Kept as documented behaviour (the user keeps SW0 up when pressing reset). |

The pixel-exact comparison was what made bugs 1 and 2 easy to find. `compare.py` reports the
first wrong pixels with their coordinates and writes a red/yellow diff image, so a wrong column
or a late line is obvious at a glance. Bug 1 would not have been found by eye at all, because a
late line still shows a plausible image.
