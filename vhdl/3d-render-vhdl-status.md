# 3D Render VHDL Status

Converting the C model in `software/hw_model/` to VHDL.

**Scope:** user-placed vertices (up to 32) → inflated 3D shape → filled,
shaded triangles drawn **over the live camera image** on HDMI.

**Reference:** `software/hw_model/` (C model),
`software/hw_model/sw-hw-model-status.md` (memory and timing estimates).

Last updated: 2026-11-30

## Existing hardware this builds on

| File | What it does now | Relevance |
|---|---|---|
| `draw_system.vhd` | Top level: PLL (100 MHz system clock), D8M camera, `image_processor`, `hdmi` | New 3D blocks get wired in here |
| `image_processor.vhd` | `video_store` → `bram` frame buffer → `filters` → pixel out | Camera background path |
| `video_store.vhd` | Camera pixels → RGB686 → frame buffer, every camera frame | Rewrites the whole frame buffer every frame |
| `bram.vhd` | Simple dual-port RAM, 1-clock read latency | Reused for all new RAMs |
| `overlay.vhd` | Was the Lab 5 filter bank (entity `filters`) | Deleted: replaced by `render3d`'s compositor (Q24) |
| `hdmi.vhd` | 640 × 480 @ 60 Hz; `pixel_req` once per active pixel, `frame_sync` during vertical blanking. 800 × 525 timing, `PIX_DIV = 4` | Sets the per-line and per-frame time budgets |
| `cursor_control.vhd` | 5 keys → `cursor_x`, `cursor_y` (10 bits each), `place` pulse. Not instantiated yet | Vertex input |
| `pixel_pkg.vhd` | RGB686 ↔ RGB888 | Reused |

**Timing facts from `hdmi.vhd`** (100 MHz system clock):
- One display line = 800 pixel times × 4 = **3,200 clocks (32 µs)**.
- Vertical blanking = 45 lines = **144,000 clocks (1.44 ms)**.
- One frame = 525 lines = **1,680,000 clocks (16.8 ms)**.

## Key constraint: camera background

The camera rewrites the frame buffer every frame, so the renderer can't draw
into it. Anything drawn would be overwritten by the next camera frame. There's
no memory for a second 640 × 480 buffer (300 of 358 M20K already used).

Proposed answer (to confirm, Q1): render one line at a time **just ahead of
the display** into a small line buffer, and choose per pixel between the
rendered object and the camera pixel as HDMI reads them out ("racing the
beam"). The C model's raster already works one line at a time.

## Design decisions

Answers to the questions below go here as they're settled.

| # | Decision | Answer | Date |
|---|---|---|---|
| Q1 | Combining 3D with camera | **Race the beam.** Render each line just before HDMI shows it, into a line buffer; per pixel, show the object where one was drawn, else the camera pixel. No frame buffer writes. | 2026-11-30 |
| Q2 | When per-frame setup runs | **In vertical blanking (1.44 ms), with a pipelined divider** (1 result per clock). No double buffering. | 2026-11-30 |
| Q3 | Top-level structure | **4 blocks + shared:** `shape_builder` → `frame_setup` → `line_renderer` → `compositor`, plus a control FSM, shared math units, and packages. | 2026-11-30 |
| Q4 | Camera background | **Live video** behind the shape. | 2026-11-30 |
| Q5 | Geometry number format | **Q16.16, 32-bit**, same as C. Narrow later only if DSPs run out. | 2026-11-30 |
| Q6 | Depth (z) width | **27-bit** (vertex store, line z-buffer). Measured depth range 13.7M–53.4M in Q16.16 (209–815 px): 26 bits unsigned, 27 signed. | 2026-11-30 |
| Q7 | Depth slope width | **32-bit Q16.16.** C model switched back to 32-bit slopes; all 11 test shapes are bit-identical to the original model (slopes never saturate; measured max 26 bits). | 2026-11-30 |
| Q8 | Divider | ~~Quartus `lpm_divide`~~ → see Q23. Was: **Quartus `lpm_divide`**, pipelined, signed, `LPM_REMAINDERPOSITIVE=FALSE` (truncate toward zero, like C). Free in every Quartus edition; sim needs `-L lpm`. | 2026-11-30 |
| Q9 | Square root | ~~Quartus `altsqrt`~~ → see Q23. Was: **Quartus `altsqrt`**, pipelined (1 result per clock), floor result like C `isqrt64`. Assumed **40-bit radicand** so one unit can serve both `inflate` (40 bits measured) and `tri_setup` (35). | 2026-11-30 |
| Q10 | Divider width | **40-bit signed numerator ÷ 32-bit signed denominator** (measured 36 ÷ 28, plus 4 bits margin). | 2026-11-30 |
| Q11 | Number of dividers | **One, shared.** `transform` runs first, then `tri_setup`; a mux switches the divider between them. ~14,000 divides per frame worst case. | 2026-11-30 |
| Q12 | Width checks in C | **Yes.** The C model stops with a message if a value doesn't fit its chosen VHDL width (`CHECK_SBITS` / `CHECK_UBITS` in `fixed.h`). | 2026-11-30 |
| Q13 | Simulator | ~~Questa/ModelSim – Intel FPGA Edition with the real IP models.~~ **Changed:** the sim machine has plain ModelSim 2020.1 and no Quartus, so simulation uses plain-VHDL models of the divider and square root (`sim_models/`). | 2026-11-30 |
| Q14 | Finishing / clearing a shape | **Out of scope.** The 3D design takes a finished point list (≤ 32 points + count) and a `build` strobe as inputs. How the user produces `done` / `clear` is decided elsewhere. | 2026-11-30 |
| Q15 | Feedback while placing points | **Cursor crosshair + a dot at each placed point**, drawn over the camera image by the compositor. | 2026-11-30 |
| Q16 | Rotation control | **Fixed spin** (about Y, fixed tilt), same as the C model, so frames compare exactly. Other options listed under Future work. | 2026-11-30 |
| Q17 | Line misses its 3,200-clock deadline | **Show what's done, camera elsewhere.** Pixels drawn so far show the object; the rest of that line shows the camera. A sticky `missed` flag is raised for debugging. | 2026-11-30 |
| Q18 | File layout | **`vhdl/render3d/`** for all new entities, packages and testbenches. Existing files stay in `vhdl/`. | 2026-11-30 |
| Q19 | RAM ownership | **The writer owns each RAM** and exposes a read port to later blocks. The control FSM makes sure writes only happen when nobody is reading (vblank). | 2026-11-30 |
| Q20 | Testing against C | **Per-block C dumps.** A `--dump` option in the C model writes each stage's output as hex; each block's testbench checks against its stage, then a top test checks `frame.hex`. | 2026-11-30 |
| Q21 | Per-frame setup speed | **Normals once per shape + overlapped divides.** Unit normals (Q2.10) are computed when the shape is built; per frame `tri_setup` only rotates them (no square root, no shade divide). Slope divides overlap across triangles. C model changed to match: shading differs from before by at most 1–2 levels of 255 on ~15% of triangles. Vertex store drops the Q4 positions (~100 → ~52 bits). | 2026-11-30 |
| Q22 | Line renderer speed | **1-clock pixels + stop at the triangle's right edge + 1-clock triangle checks.** First full run missed the 3,200-clock line deadline (blob, frame 4: worst line 3,856 clocks, 113 lines late). Counted from that run's data: these bring the worst line to 2,387 (frame 4) / 2,246 (frame 0). Same pixels as the C model; only fewer clocks. | 2026-11-30 |
| Q23 | Divider and square root | **Plain VHDL, no vendor IP** (replaces Q8/Q9's `lpm_divide` / `altsqrt`). The device is an Agilex 5 (Quartus Prime Pro), where directly instantiating those IP blocks may not work. `div_pipe`: pipelined restoring divider, 1 quotient bit per stage, latency 42. `sqrt_pipe`: digit-by-digit, one input at a time, 20 clocks. Same results (checked in Python against C over 300,000 random cases); ModelSim now simulates exactly the code Quartus synthesizes. | 2026-11-30 |
| Q24 | System integration | `render3d` replaces `filters` in `image_processor`. 5 keys (`cursor_control`: down, up, right, left, place) + a **done** button (build, 3+ points) + reset (only way to clear). New `point_list` stores up to 32 placed points. Camera filters dropped. Crosshair size from Katie's overlay (arms 10 px, 3 px thick). `led_missed` debug output. | 2026-11-30 |

### What Round 1 implies

- **Two line buffers (ping-pong).** While HDMI shows line *y* from one
  buffer, `line_renderer` draws line *y + 1* into the other. Line 0 is drawn
  during vertical blanking.
- **Per-line deadline: 3,200 clocks.** Model averages: blob ~460 clocks/line
  plus pixel filling; biggest square ~1,670 plus filling. Busy lines may run
  longer than average; what happens if a line misses its deadline is a
  Round 3 question.
- **Line sync.** `hdmi` only gives `pixel_req` and `frame_sync`, so the
  renderer counts `pixel_req` pulses (640 per line) to know which line is
  showing, or `hdmi` gets a new line-start output.
- **Setup deadline: 144,000 clocks.** `transform` + `tri_setup` must finish
  in vertical blanking. With a pipelined divider the blob needs ~0.5 ms; the
  per-triangle square root (32 steps) for 3,358 triangles is ~1.1 ms on its
  own, so it may need pipelining too (Round 2).
- **Coverage flag.** The compositor needs to know which pixels the object
  covered: either a 21st "drawn" bit per line-buffer pixel, or "depth ≠ far".
- **`filters` is replaced.** `image_processor`'s read path feeds the
  compositor instead of the filter bank.

## Measured value ranges (C model)

Measured with an instrumented copy of the C model over all 11 test shapes
(7 in `points/` plus 32-point circles 246/470 px and squares 240/470 px),
all 32 frames each. "Bits" is the minimum width; choose VHDL widths with a
margin.

| Value | Where | Min .. max | Bits needed |
|---|---|---|---|
| Divide numerator `FOCAL × x1`, `FOCAL × y1` | `transform` | −10.1G .. 10.2G | 35 signed |
| Divide denominator `z2` (depth) | `transform` | 13.7M .. 53.4M | 27 signed (26 unsigned) |
| Projected offset (quotient) | `transform` | −326 .. 402 px | 10 signed |
| Rotated x1 / y1 / z2 before translate | `transform` | ±19.9M | 26 signed |
| Camera-space Q4 position (for normals) | `transform` | −4,834 .. 13,041 | 15 signed |
| Screen x / y | `transform` | −162 .. 643 px | 11 signed |
| Triangle area (slope denominator) | `tri_setup` | 1 .. 2,044 | 12 signed |
| Slope numerators | `tri_setup` | ±49.5M | 27 signed |
| Slopes `dzdx`, `dzdy` (quotient) | `tri_setup` | ±33.3M | 26 signed |
| Normal components (after shrink) | `tri_setup` | ±147K | 19 signed |
| Square-root input `n·n` | `tri_setup` | 0 .. 23.8G | 35 unsigned |
| Shade numerator `DIFFUSE × dot` | `tri_setup` | 0 .. 6.4G | 33 unsigned |
| Shade denominator `len × 256` | `tri_setup` | 0 .. 39.5M | 26 unsigned |
| Square-root input (heights) | `inflate` | 0 .. 928G | 40 unsigned |
| Height `h` | `inflate` | 0 .. 5.78M (88 px) | 24 signed |
| Edge function value | `raster` | ±2,166 | 13 signed |
| Pixel depth | `raster` | 14.3M .. 53.4M | 27 signed |

**What this means for the divider:** every divide fits in a **36-bit signed
numerator ÷ 28-bit signed denominator**. That's much smaller than the 48 ÷ 32
placeholder. Shapes wider than 496 px (32 px cells) weren't in the test set,
so a few bits of margin are worth keeping.

## Questions

### Round 1: architecture ✅
- [x] Q1 Where the 3D image is combined with the camera
- [x] Q2 When per-frame setup (`transform` + `tri_setup`) runs
- [x] Q3 Top-level block structure
- [x] Q4 Camera background behaviour

### Round 2: numbers and widths ✅
- [x] Q5 Geometry number format
- [x] Q6 Depth width
- [x] Q7 Slope width
- [x] Q8 Divider IP
- [x] Q9 Square root
- [x] Q10 Divider width
- [x] Q11 Number of dividers
- [x] Q12 Width checks in C. **Done:** checks are in `transform`, `tri_setup`,
  `inflate` and `raster`. None fire on the 11 test shapes, and the output is
  unchanged. A deliberately too-small width (25-bit depth) stops the model
  with `transform.c:42: vertex depth z2 = 37366592 doesn't fit in 25 signed
  bits`.

Still open for later: widths of screen x/y, the Q4 normal positions, height
and edge accumulators (measured above; to be set when those modules are
written, each with its own check).

### Simulating the Quartus IP

`lpm_divide` (library `lpm`) and `altsqrt` (library `altera_mf`) have
simulation models in `<quartus>/eda/sim_lib/`. Questa/ModelSim – Intel FPGA
Edition has them precompiled (`vsim -L lpm -L altera_mf`); other simulators
need them compiled once. Proposed: wrap each IP in our own entity with two
architectures, `ip` (the real IP) and `behav` (plain VHDL: `numeric_std` `/`
or a square root, plus a shift register of the same latency), so module
testbenches don't depend on Intel's libraries. **Settled by Q13 (changed):** the
simulation machine has only plain ModelSim, so `sim_models/div_pipe_sim.vhd`
and `sim_models/sqrt_pipe_sim.vhd` are the plain-VHDL versions: same entity
names and ports, `numeric_std` `/` (truncates toward zero) and a bit-by-bit
square root, each followed by a shift register of the IP's latency.
`render3d.do` compiles those instead of `div_pipe.vhd` / `sqrt_pipe.vhd`;
Quartus synthesis compiles the IP wrappers. The IP wrappers themselves are
therefore only checked by Quartus (see Known risks).

### Round 3: simulator, user input and display ✅
- [x] Q13 Simulator
- [x] Q14 Finishing / clearing a shape (out of scope)
- [x] Q15 Feedback while placing points
- [x] Q16 Rotation control

### Round 4: deadline, organization and verification ✅
- [x] Q17 Missed line deadline
- [x] Q18 File layout
- [x] Q19 RAM ownership
- [x] Q20 Testing against C

### Assumed without asking (say if any are wrong)
- **Coding style follows the existing files:** ports are `std_logic` /
  `std_logic_vector`; `numeric_std` `signed` / `unsigned` inside; active-high
  reset; one 100 MHz system clock.
- **RAMs use the existing `bram.vhd`** (1-clock read latency, generic width).
- **Colour stays fixed orange** with flat shading, as in the C model.
- **Line sync by counting `pixel_req`** (640 per line) plus `frame_sync`,
  so `hdmi.vhd` doesn't need changes.
- **One square-root unit shared** by `inflate` (once per shape) and
  `tri_setup` (every frame); they never run at the same time.

## Module status

Renderer code is in `vhdl/render3d/` (tests in `vhdl/render3d/tb/`); the
system-level files are in `vhdl/`. Everything up to `render3d` has passed
its testbenches in ModelSim (all 7 shapes x 5 angles, bit-exact with the C
model). The plain-VHDL divider and square root (Q23) and the system
integration (Q24) are new and not yet simulated.

```
 point list + build ─▶ shape_builder ─▶ frame_setup ─▶ line_renderer ─▶ compositor ─▶ hdmi
                       once per shape    every frame     every line,       per pixel      ▲
                       stroke            in vblank       1 ahead of the    cursor >       │
                       inflate_mask      transform       display           point >        │
                       inflate_height    tri_setup       2 line buffers    object >       │
                       normals_gen                                         camera         │
 d8m ─▶ video_store ─▶ bram (frame buffer, camera only) ───────────────────────┘            │
 render_ctrl: EMPTY → BUILD → (per frame) WAIT_VB → SETUP → LINE0 ───────────────────────────┘
 shared: div_pipe, sqrt_pipe (plain VHDL), sin_rom; render_pkg, fixed_pkg
 keys ─▶ cursor_control ─▶ point_list ─▶ (point list + build)    done_n ─▶ point_list
```

| File | Entity / package | Lines | Owns (RAMs) | Runs | C reference | Written | Tested |
|---|---|---|---|---|---|---|---|
| `render_pkg.vhd` | package | 169 | — | — | `config.h`, `dump.h` | ✅ | ✅ |
| `fixed_pkg.vhd` | package | 56 | — | — | `fixed.h` | ✅ | ✅ |
| `sin_table_pkg.vhd` | package (generated by `make dump`) | 266 | — | — | `sin_rom.c` | ✅ | ✅ |
| `div_pipe.vhd` | `div_pipe` | 115 | — | Shared | C `/` | ✅ (rewritten, Q23) | ⬜ |
| `sqrt_pipe.vhd` | `sqrt_pipe` | 120 | — | Shape build | `isqrt64` | ✅ (rewritten, Q23) | ⬜ |
| `sin_rom.vhd` | `sin_rom` | 32 | ROM | Every frame | `sin_rom.c` | ✅ | ✅ |
| `stroke.vhd` | `stroke` | 150 | — | Once per shape | `stroke.c` | ✅ | ✅ |
| `inflate_mask.vhd` | `inflate_mask` | 216 | — | Once per shape | `inflate.c` (first half) | ✅ | ✅ |
| `inflate_height.vhd` | `inflate_height` | 185 | — | Once per shape | `inflate.c` (second half) | ✅ | ✅ |
| `normals_gen.vhd` | `normals_gen` | 231 | — | Once per shape | `normals.c` | ✅ | ✅ |
| `shape_builder.vhd` | `shape_builder` | 178 | points, outline, distance, grid, normals | Once per shape | — | ✅ | ✅ `tb_shape_builder` |
| `transform.vhd` | `transform` | 207 | — | Every frame | `transform.c` | ✅ | ✅ |
| `tri_setup.vhd` | `tri_setup` | 354 | group boxes | Every frame | `tri_setup.c` | ✅ | ✅ |
| `frame_setup.vhd` | `frame_setup` | 153 | vertex store, triangle RAM | Every frame | — | ✅ | ✅ `tb_frame_setup` |
| `line_renderer.vhd` | `line_renderer` | 271 | 2 line buffers | Every line | `raster.c` | ✅ | ✅ |
| `compositor.vhd` | `compositor` | 127 | — | Every pixel | — (new) | ✅ | ✅ |
| `render_ctrl.vhd` | `render_ctrl` | 114 | — | Always | `main.c` | ✅ | ✅ |
| `render3d.vhd` | `render3d` | 134 | point copy for overlay | Top | `main.c` | ✅ | ✅ `tb_render3d` |

System integration (Q24), in `vhdl/`:

| File | Entity | What | Written | Tested |
|---|---|---|---|---|
| `point_list.vhd` | `point_list` | stores placed points (up to 32); debounced done button → `build` | ✅ | ✅ `tb_image_processor` |
| `cursor_control.vhd` | `cursor_control` | existing, now two-process: 5 keys → cursor x, y and `place` | ✅ | ✅ `tb_cursor_control` (PASS, 24 checks); ✅ `tb_image_processor` |
| `image_processor.vhd` | `image_processor` | video_store + bram + cursor_control + point_list + render3d | ✅ | ✅ `tb_image_processor` (matches C + overlay) |
| `draw_system.vhd` | `draw_system` | top level: PLL, D8M, image_processor, HDMI; ports `keys_n[4:0]`, `done_n`, `led_missed` | ✅ | — (Quartus) |

Quartus file list, settings and pins: `docs/SYNTHESIS.md`.

### How to test

Two steps on two machines. The simulation only **writes** results; all
checking happens afterwards on the laptop. One folder per shape (7 shapes:
blob, circle, l_shape, letter_a, letter_s, square, star).

**0. Laptop, only when shapes or the C model change:**
```
cd software/hw_model && make dump      # all shapes, frames 0 4 8 12 16
```
Commit `vhdl/render3d/tb_data/*/{points,grid,normals}.hex` (the inputs,
280 KB); the rest of `tb_data/` stays local.

**1. ModelSim machine** (plain ModelSim 2020.1, no Quartus, no C):
```
git pull
cd sim
./run_all.sh                     # every shape: ~2 min each
./run_all.sh square star         # or just some
git add out && git commit -m "sim results" && git push
```
Single runs: `vsim -c -do "do render3d.do <tb> [shape] [-gNAME=value]"`,
e.g. `do render3d.do tb_frame_setup square -gFRAME=8`. Results go to
`sim/out/<shape>/`.

**2. Laptop:**
```
git pull
python3 sim/compare.py           # every shape in sim/out/
python3 sim/compare.py square    # or one
```
Per shape: `OK` or the first 10 differences per file, the timing lines from
the logs (build clocks, setup clocks, slowest line, `missed`), and a summary.
Images: `sim/out/<shape>/diff_fNN.ppm` (VHDL frame dimmed; red = wrong
where the object should be, yellow = object where the camera should be).

| Testbench | Input | Writes to `sim/out/<shape>/` | Covers |
|---|---|---|---|
| `tb_shape_builder` | `points.hex` | `grid.hex`, `normals.hex` | stroke, inflate_mask, inflate_height, normals_gen, sqrt, divider |
| `tb_frame_setup` (`-gFRAME=N`) | `grid.hex`, `normals.hex` | `verts_fNN.hex`, `tris_fNN.hex`, `groups_fNN.hex` | sin_rom, transform, tri_setup, divider |
| `tb_render3d` (`-gSAVE_STEP`, `-gSAVE_LAST`) | `points.hex` | `render3d_fNN.ppm` (frames 0, 4, 8, 12, 16), slowest line + `missed` in the log | everything, with HDMI timing; camera alignment |
| `tb_image_processor` (shape `blob8`) | `points.hex` (on the 8-px grid) | `system_f00.ppm`, `system_f04.ppm`, `missed` in the log | whole system: fake camera → video_store → bram; keys → cursor_control → point_list → done → render3d; compared with C object + camera + crosshair + point dots |
| `tb_cursor_control` (self-checking) | — | log only: `out/cursor/tb_cursor_control.log` ends with PASS / FAIL | `cursor_control`: one move per press, debounce, hold-to-repeat timing, a second key while one is held, all 4 screen edges, place as a button and as a switch held down, switch down through reset |

Frame N is rotated N x 11.25 degrees about Y (4 = 45, 8 = 90 side view,
16 = 180 back).

### Interfaces (summary)

- **All RAMs** are `bram.vhd`: write port + read port, data 1 clock after the
  read address.
- **Blocks** start on a 1-clock `start`/`build` pulse and answer with a
  1-clock `done` pulse.
- **Divider / square root:** one input per clock, result `DIV_LATENCY` (20) /
  `SQRT_LATENCY` (10) clocks later, with `valid`. The divider also carries a
  52-bit tag so a block can keep issuing and match results as they return.
  A block only sees results while it owns the divider.
- **Display:** same handshake as `filters` (address advances on `pixel_req`,
  data 1 clock later, pixel registered), so `render3d` drops in where
  `filters` was.

### Implementation choices made while coding

| Choice | Why |
|---|---|
| `inflate` split into `inflate_mask` + `inflate_height` | Shorter modules; each is one job |
| New `normals_gen` | Q21 |
| Sine table as a generated VHDL constant (`sin_table_pkg`), not a `.mif` | Works in Questa and Quartus with no file paths; generated by the C model, so values match exactly |
| Line buffers hold covered + colour + depth (48 bits); the display clears each pixel as it reads it | No 640-clock clear per line; adds ~3 M20K over the earlier estimate |
| `render_ctrl` generic `FRAMES_PER_STEP` = 4 | The C model's 8 steps per frame is one turn every 0.5 s at 60 Hz; 4 frames per step is ~2 s. Testbench uses 1 to match C frame numbers |
| Rendering a pixel takes 2 clocks (read, then compare/write) | Simplest correct version; 1 clock with pipelining if line deadlines are missed |

### Known risks (check in the first Quartus/Questa runs)

| Risk | Where | What to do if it bites |
|---|---|---|
| Compile errors | Everything | Expected: none of it has been compiled. Fix and rerun |
| 100 MHz timing | `normals_gen` CROSS/NORM (48-bit multiplies), `tri_setup` SHADE1, `line_renderer` SPAN, `inflate_mask` EDGES | Split the state into two |
| DSP block count | Multiplies are not shared between states (~100 DSPs possible) | Share multipliers, or narrow Q16.16 (Q5) |
| Busy lines miss the 3,200-clock deadline | `line_renderer` (biggest shapes) | Happened in the first run; fixed by Q22 for the blob (worst 2,387). Bigger shapes (square, letters) not yet measured. Check `missed` in the `tb_render3d` log |

## Future work

Out of scope for the first version; listed so they aren't lost.

| Item | Notes |
|---|---|
| Keys rotate the shape | After the shape is built, the direction keys change the Y and X angles instead of moving the cursor. Frame-by-frame C comparison would then need the same key sequence fed to the model. (Q16 option) |
| Switches set spin speed / axis | Spins automatically; switches pick the axis, speed, or pause. (Q16 option) |
| Done / clear controls | How the user finishes or clears a shape (switches, long-press, or closing the outline on the first point). Q14 put it out of this design's scope. |

## Before coding

| # | Item | Status |
|---|---|---|
| 1 | C `--dump` option writing each stage's output as hex | ✅ `make dump` (formats in `software/hw_model/dump.h`) |
| 2 | Port + handshake spec per entity | ✅ In each entity's header comment; summary under Interfaces |
| 3 | Frame-buffer read alignment in the compositor | ✅ Same counter/latency scheme as `filters`; `tb_render3d` checks it with a camera pattern |
| 4 | DSP estimate | ⬜ Moved to Known risks: check the Quartus fit report |
| 5 | Questa script | ✅ New `sim/render3d.do` (the existing `sim/sim.do` is untouched) |

## Next steps

**Integration (Q23, Q24), not yet simulated:** plain-VHDL divider and square
root; `point_list`; `image_processor` and `draw_system` wired to `render3d`;
`tb_image_processor`; `syn/draw.sdc` (was empty); file list and pins in
`docs/SYNTHESIS.md`.

1. **You:** `./run_all.sh` on the ModelSim machine (now also runs
   `tb_image_processor` on blob8), push `sim/out/`. Every block test should
   still match exactly (only the divider latency changed: setup clocks go
   up slightly); the system test should match its expected picture.
2. Quartus Pro: create the project from `docs/SYNTHESIS.md`, compile,
   check timing (100 MHz) and resources.
3. Pin assignments for `keys_n[4:0]`, `done_n`, `reset_n`, `led_missed`.

**Status (2026-11-30): every testbench matches the C model exactly, for all
7 shapes at 5 angles** (frames 0, 4, 8, 12, 16 = 0, 45, 90, 135, 180
degrees): grid, normals, vertices, triangles, group boxes, and every pixel
of the 35 displayed frames (object and camera). No line ran out of time.

| Shape | Build (clocks) | Slowest setup (clocks, of 144,000) | Slowest line (clocks, of 3,200) |
|---|---|---|---|
| blob | 113,444 | 44,906 (31%) | 2,494 (78%) |
| circle | 184,752 | 43,146 (30%) | 2,449 (77%) |
| l_shape | 95,253 | 38,071 (26%) | 2,370 (74%) |
| letter_a | 166,026 | 35,652 (25%) | 1,936 (61%) |
| letter_s | 148,044 | 40,116 (28%) | 2,454 (77%) |
| square | 116,522 | 41,471 (29%) | **2,546 (80%)** |
| star | 118,946 | 31,716 (22%) | 1,795 (56%) |

Build is at most 1.8 ms (once per shape). The line counts agree with the
estimate from the C data to within 16 clocks.

Fixed along the way: wrong line buffer on pixel x = 639; lines running out
of time (Q22 speed-ups); delta-cycle range errors after the two-process
conversion (one count of headroom on the collector counters).

1. Compile in Quartus: timing at 100 MHz (risky paths under Known risks)
   and DSP / M20K use. Simulation can't show either.
2. Wire `render3d` into `image_processor` in place of `filters`, and decide
   where the point list comes from (Q14).
3. Optional: more angles (`make dump FRAMES="..."`, `-gSAVE_LAST`) or new
   shapes (add `points/<name>.txt`, `make dump`, commit the 3 inputs).

## State machines

Every non-trivial FSM, in pipeline order. Each is also described in the
header comment of its file.

All use the two-process style from the earlier labs (Lab 6):
- `clocked_process : process (clock, reset)`: asynchronous reset, then on
  each rising edge every register `x` takes its next value `x_c`.
- `fsm_process : process (all)`: first holds every register (`x_c <= x`)
  and sets pulses to '0', then `case state is ... when OTHERS =>` computes
  the next values. States are named `S_...`.
- Registered outputs are internal `x_r` / `x_c` pairs driven to the port
  (`done <= done_r`), so every output keeps the same clock timing as before.
- `transform` and `tri_setup` have a second combinational process,
  `collect_process`, for the collector; both share one `clocked_process`.

| FSM | File | States (in order) | What it does |
|---|---|---|---|
| Build sequencer | `shape_builder.vhd` | S_IDLE → S_STROKE → S_MASK → S_HEIGHT → S_NORMALS → S_IDLE | Runs the 4 shape stages one after another on `build`; pulses `done` |
| Curve | `stroke.vhd` | S_IDLE → (S_RD_ADDR ↔ S_RD_WAIT) ×4 → S_CALC ×8 → … → S_FINISH | Per placed point: read 4 neighbours, write 8 outline points |
| Inside mask | `inflate_mask.vhd` | S_IDLE → S_BBOX → S_SHIFT_UP → S_PARAMS → per vertex: S_PREV_ADDR → S_PREV_WAIT → S_EDGES → S_WRITE → … → S_FINISH (S_CLEAR if < 3 points) | Bounding box and cell size, then a crossing test of every grid vertex against every outline edge |
| Distance + heights | `inflate_height.vhd` | S_IDLE → per vertex: S_SELF_ADDR → S_SELF_WAIT → (S_NB_ADDR ↔ S_NB_WAIT) ×4 → S_WRITE_D → S_NEXT_V; 3 passes FWD, BWD, HEIGHT (HEIGHT pass: S_SQ_ISSUE → S_SQ_WAIT → S_WRITE_G) → S_FINISH | Two chamfer passes over the grid, then one square root per inside vertex |
| Normals | `normals_gen.vhd` | S_IDLE → per cell: (S_C_ADDR ↔ S_C_WAIT) ×4 → S_ZERO0/S_ZERO1 or per half: S_CROSS → S_CROSS2 → S_NORM → S_NORM2 → S_SQ_ISSUE → S_SQ_WAIT → S_DIV_ISSUE ×3 → S_DIV_WAIT ×3 → S_WRITE → S_NEXT_CELL → S_FINISH | Unit normal per front triangle: cross product, length, 3 divides |
| Frame sequencer | `frame_setup.vhd` | S_IDLE → (S_TRIG_ADDR ↔ S_TRIG_WAIT) ×4 → S_XFORM → S_TRIS → S_IDLE | Reads cos/sin of both angles, runs transform then tri_setup; pulses `done` |
| Vertex front end | `transform.vhd` | S_IDLE → per vertex: S_GRID_RD → S_GRID_WAIT → S_ROT1 → S_ROT2 → S_MOVE → S_ISSUE_X → S_ISSUE_Y (or S_SKIP) → S_NEXT_V → S_WAIT_DONE | Rotates and translates each vertex and issues its 2 divides. A separate **collector** process writes each vertex when its y result returns |
| Triangle front end | `tri_setup.vhd` | S_IDLE → per cell: (S_CELL_ADDR ↔ S_CELL_WAIT) ×4 → per half: (S_VERT_RD ↔ S_VERT_WAIT) ×4 → S_CALC_AREA → S_ORIENT → S_CLIP → S_SHADE1 → S_SHADE2 → S_SHADE3 → S_SHADE4 → S_ISSUE_X → S_ISSUE_Y → S_NEXT_HALF → S_NEXT_CELL → S_WAIT_DONE | Sets up each visible triangle and issues its 2 slope divides. A separate **collector** writes the entry and grows its group box when the dzdy result returns |
| Line renderer | `line_renderer.vhd` | S_INIT → S_IDLE → S_GROUP_CHK → S_TRI_RD → S_TRI_CHK (1 clock per skipped triangle) → (S_VERT_RD ↔ S_VERT_WAIT) ×3 → S_SPAN → S_PIX (1 clock per pixel; the depth test/write is a second pipeline stage) → back to S_TRI_RD / S_GROUP_CHK / S_IDLE | Per line: skip groups, skip triangles, fetch corners, scan the span until it leaves the triangle. A new `line_start` while busy abandons the line and sets `missed` |
| Control | `render_ctrl.vhd` | S_EMPTY → S_BUILD → S_WAIT_VB → S_SETUP → S_LINE0 → S_WAIT_VB … | Build on request; every vertical blank run frame_setup, then start line 0; advance the angle every `FRAMES_PER_STEP` frames |
| Square root | `sqrt_pipe.vhd` | S_IDLE → S_RUN (20 clocks, one root bit each) → S_IDLE | One square root at a time (only during a build) |
| Cursor | `../cursor_control.vhd` | S_IDLE → S_MOVE → S_WAIT_HELD → (released: S_IDLE / held: S_MOVE after 0.4 s, then every 40 ms) | Moves the cursor 8 px per direction press, with hold-to-repeat; place is a separate 1-clock pulse. Converted to two-process (behaviour unchanged) |

The compositor has no FSM: two counters (x, y) and a per-pixel choice.

