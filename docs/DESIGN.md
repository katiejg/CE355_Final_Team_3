# Design

This section covers the modules we wrote for the 3D renderer (`vhdl/render3d/`) and for system
integration (`point_list`, `cursor_control`, and the changes to `bram`). The camera input
(`d8m`, `video_store`) and the HDMI output (`hdmi`) come from the earlier labs and are mostly
unchanged.

## 1. Overview and the main constraint

The user places up to 32 points with the buttons. The hardware then turns the outline into a
"puffed-up" 3D shape, spins it, and draws it as shaded triangles over the live camera image at
640 × 480, 60 Hz. Everything runs on one 100 MHz system clock.

**The main constraint was memory.** The camera frame buffer (640 × 480 × 20 bits) already uses
300 of the device's 358 M20K blocks, and the camera rewrites it every frame. This had two
results:

1. **We cannot draw into the frame buffer.** The camera would overwrite the drawing on the
   next frame.
2. **We cannot add a second frame buffer.** There is no room for one.

So the renderer **races the beam** (decision Q1). It draws each screen line into a small line
buffer just before HDMI displays that line. For each pixel, the compositor shows the object
where one was drawn and the camera pixel everywhere else. The work is split by how often it has
to happen:

| Stage | Runs | Time budget | Worst measured |
|---|---|---|---|
| `shape_builder`: points → outline → height grid → normals | once per build | none (≈ 2 ms is fine) | 203,694 clocks (2.0 ms) |
| `frame_setup`: rotate, project, set up triangles | every frame, in vertical blanking | 144,000 clocks (45 lines) | 45,986 (32%) |
| `line_renderer`: fill one line's triangles with a z-buffer | every line, one line ahead | 3,200 clocks (one line) | 2,574 (80%) |
| `compositor`: pick cursor / point / object / camera | every pixel | 4 clocks | 2 clocks |

**Alternatives we rejected:**
- **Render a whole frame into a buffer.** There is no memory for it.
- **Draw only in vertical blanking.** 1.44 ms is far too short to fill thousands of triangles.
- **Leave out the camera.** The live camera background was part of the proposal (Q4).

**Development method.** We first wrote a bit-accurate C model (`software/hw_model/`). It has one
C file per VHDL entity, uses the same fixed-point maths, and has arrays the same size as the
RAMs. Every number format below was chosen in the C model first, and checked there against
measured value ranges (see §4). The VHDL then had to match the C model exactly. This is
described in [VERIFICATION.md](VERIFICATION.md).

```
 keys ─▶ cursor_control ─▶ point_list ─▶ shape_builder ─▶ frame_setup ─▶ line_renderer ─▶ compositor ─▶ hdmi
                                         once per shape   every frame     every line       every pixel
                                         stroke           (vblank)        2 line buffers   cursor >
                                         inflate_mask     sin_rom                          point >
                                         inflate_height   transform                        object >
                                         normals_gen      tri_setup                        camera
 d8m ─▶ video_store ─▶ bram (camera frame buffer) ──────────────────────────────────────────────▲
 render_ctrl sequences everything.  Shared units: div_pipe (both stages), sqrt_pipe (build only).
```

## 2. State machines

Every FSM uses the two-process style from the labs. `clocked_process` holds the registers and an
asynchronous reset. `fsm_process` first sets every next value `x_c <= x` and every pulse to `'0'`,
then works out the changes in a `case` statement. Outputs are registered (`x_r`), so each block's
`start` and `done` are clean 1-clock pulses. Every block uses the same handshake: it starts on a
`start` pulse and answers with a `done` pulse. Every RAM is a `bram` with a 1-clock read latency,
so most FSMs pair an `_ADDR` state with a `_WAIT` state.

### 2.1 `render_ctrl`: system sequencer

```mermaid
stateDiagram-v2
    [*] --> S_EMPTY
    S_EMPTY --> S_BUILD : build / sb_start
    S_BUILD --> S_WAIT_VB : sb_done / angle = 0
    S_WAIT_VB --> S_BUILD : build or pending / sb_start
    S_WAIT_VB --> S_SETUP : frame_sync rising edge / fs_start
    S_SETUP --> S_LINE0 : fs_done
    S_LINE0 --> S_WAIT_VB : line0 pulse, obj_en = 1, angle += 8 every 4th frame
```

- **Purpose.** It makes sure the RAMs are never written while they are being read (Q19). Each
  RAM has one writer. `frame_setup` rewrites the vertex and triangle RAMs only inside vertical
  blanking (`S_SETUP`), when `line_renderer` is idle. `S_LINE0` then draws line 0 before the
  display reaches it. After that, the compositor starts each later line.
- **Divider ownership.** `div_shape` is `'1'` only in `S_BUILD`. It switches the one shared
  divider between `shape_builder` and `frame_setup`.
- **Build requests.** A build requested while busy sets a `pending` flag and is handled at the
  next `S_WAIT_VB`. The object is hidden (`obj_en = 0`) during a build, because the grid RAMs are
  being rewritten.
- **Angle.** The angle restarts at 0 on every build. As a result, hardware frame
  `k × FRAMES_PER_STEP` is exactly the C model's frame `k`, so the two can be compared frame by
  frame.

### 2.2 `shape_builder`: build pipeline (once per shape)

```mermaid
stateDiagram-v2
    [*] --> S_IDLE
    S_IDLE --> S_STROKE : build / latch pt_count
    S_STROKE --> S_MASK : stroke done
    S_MASK --> S_HEIGHT : mask done
    S_HEIGHT --> S_NORMALS : height done
    S_NORMALS --> S_IDLE : normals done / done pulse
```

This is a plain sequencer over four sub-FSMs, each in its own file:

| Sub-FSM | States | What it does |
|---|---|---|
| `stroke` | `IDLE → (RD_ADDR ↔ RD_WAIT)×4 → CALC×8 → … → FINISH` | For each point, reads its 4 neighbours, then writes 8 Catmull-Rom curve points (256 outline points at most). |
| `inflate_mask` | `IDLE → BBOX → SHIFT_UP → PARAMS → per vertex: PREV_ADDR → PREV_WAIT → EDGES → WRITE → FINISH` | Finds the bounding box and picks a power-of-two cell size. Then it runs an even-odd crossing test for each of the 32 × 32 grid vertices, streaming one outline point per clock. |
| `inflate_height` | `per vertex: SELF_ADDR → SELF_WAIT → (NB_ADDR ↔ NB_WAIT)×4 → WRITE_D`, over 3 passes (forward, backward, height); the height pass adds `SQ_ISSUE → SQ_WAIT → WRITE_G` | Runs two chamfer distance passes, then computes one square root per inside vertex. |
| `normals_gen` | `per cell: (C_ADDR ↔ C_WAIT)×4 → per half: CROSS → CROSS2 → NORM → NORM2 → SQ_ISSUE → SQ_WAIT → DIV_ISSUE×3 → DIV_WAIT×3 → WRITE` | Computes a unit normal per triangle from a cross product, a length (square root), and 3 divides. |

The multiply states were split in two (`CROSS/CROSS2`, `NORM/NORM2`) to meet 100 MHz. As one
state each, the 48-bit multiply-add chains did not fit in a 10 ns clock. These states run only
during a build, so the extra clocks cost almost nothing.

### 2.3 `transform` and `tri_setup`: front end plus collector

These two per-frame blocks need about 4,000 (vertex) and 2,100 (triangle) divides per frame. A
plain FSM that issues a divide and waits 42 clocks for the answer would take about 250,000
clocks, which does not fit in the 144,000-clock vertical blanking. So each block is **two FSMs
running at the same time**. Both are combinational processes that share one `clocked_process`.

```mermaid
stateDiagram-v2
    direction LR
    state "Front end (transform)" as FE {
        [*] --> S_GRID_RD
        S_GRID_RD --> S_GRID_WAIT
        S_GRID_WAIT --> S_SKIP : vertex not inside
        S_GRID_WAIT --> S_ROT1 : inside
        S_ROT1 --> S_ROT2 : rotate about Y
        S_ROT2 --> S_MOVE : rotate about X
        S_MOVE --> S_SKIP : behind near plane
        S_MOVE --> S_ISSUE_X : translate
        S_ISSUE_X --> S_ISSUE_Y : divide x/z
        S_ISSUE_Y --> S_NEXT_V : divide y/z
        S_SKIP --> S_NEXT_V : dummy divide 0/1, invalid
        S_NEXT_V --> S_GRID_RD : more vertices
        S_NEXT_V --> S_WAIT_DONE : all 2048 issued
    }
```

- **Front end.** It works out one vertex (or triangle) and issues its divides into `div_pipe`,
  then moves on without waiting.
- **Tag.** Each divide carries a **tag** through the divider (up to 52 bits). The tag holds
  everything needed to finish the job: whether this is the x or the y result, a valid bit, the
  vertex address, and the depth. For a triangle it holds the line range, cell ID and colour.
- **Collector.** It has no states beyond "holding the first result". When a tagged result comes
  out, it stores the first one, then writes the finished vertex or triangle entry when the
  second one arrives. In `tri_setup`, the collector also grows that triangle's group box (§5).
- **Skipped vertices.** A vertex that is not drawn still sends one dummy divide (0 / 1), marked
  invalid. Results therefore come back in the same order as the C model's loop, so the RAM
  contents match the model word for word.

`tri_setup`'s front end has the same pattern:
`CELL_ADDR ↔ CELL_WAIT → (VERT_RD ↔ VERT_WAIT)×4 → CALC_AREA → ORIENT → CLIP → SHADE1 → SHADE2 →
SHADE3 → ISSUE_X → ISSUE_Y`. Shading was first done in one state and took about 21 ns. It is now
split into three states, one multiply level each.

### 2.4 `line_renderer`: per-line rasterizer (the critical FSM)

```mermaid
stateDiagram-v2
    [*] --> S_INIT
    S_INIT --> S_IDLE : both line buffers cleared
    S_IDLE --> S_GROUP_CHK : line_start(y)
    S_GROUP_CHK --> S_GROUP_CHK : group misses line y
    S_GROUP_CHK --> S_TRI_RD : group box covers y
    S_GROUP_CHK --> S_IDLE : all 62 groups checked
    S_TRI_RD --> S_TRI_CHK
    S_TRI_CHK --> S_TRI_CHK : triangle k-1 misses y (1 clock each)
    S_TRI_CHK --> S_VERT_RD : triangle on line y
    S_TRI_CHK --> S_GROUP_CHK : group finished
    S_VERT_RD --> S_VERT_WAIT
    S_VERT_WAIT --> S_VERT_RD : fewer than 3 corners read
    S_VERT_WAIT --> S_SPAN : 3 corners
    S_SPAN --> S_PIX : set up edges and depth at x = xmin
    S_PIX --> S_PIX : next pixel (1 clock)
    S_PIX --> S_TRI_RD : past xmax, or left the triangle
```

A new `line_start` that arrives while the renderer is still busy abandons the old line and sets
the sticky `missed` flag, which drives an LED (Q17). The object pixels already drawn on that line
are shown, and the camera shows through the rest.

**Speed.** The first full simulation missed the deadline: the worst line took 3,856 clocks
against a budget of 3,200. We made three changes (Q22), and none of them changes the output
pixels:

- **1-clock pixels.** `S_PIX` reads pixel x from the line buffer while a second pipeline stage
  (`p_*` registers) does the depth test and write for pixel x − 1.
- **1-clock triangle rejects.** `S_TRI_CHK` checks triangle k − 1's line range while triangle k
  is being read.
- **Early exit.** A triangle's covered pixels on one line always form one unbroken run, so the
  scan stops as soon as it leaves the triangle (`was_in`), instead of running to `xmax`.

The worst line is now 2,574 clocks (80% of the budget).

### 2.5 Smaller FSMs

- **`sqrt_pipe`.** `S_IDLE → S_RUN (20 clocks) → S_IDLE`. It works out one root bit per clock.
- **`frame_setup`.** `S_IDLE → (S_TRIG_ADDR ↔ S_TRIG_WAIT)×4 → S_XFORM → S_TRIS`. It reads cos and
  sin for both angles, then runs `transform` and then `tri_setup`.
- **`cursor_control`.** `S_IDLE → S_MOVE → S_WAIT_HELD`, with hold-to-repeat back to `S_MOVE`.
  Each input is synchronised with 2 flip-flops and debounced. A press moves the cursor 8 px,
  stopping at the screen edges. Holding a key repeats after 0.4 s, then every 40 ms. `place` is a
  separate 1-clock pulse that fires on the falling edge, so it also works from a switch.
- **`point_list` and `compositor`.** Neither has an FSM. `point_list` is a counter plus two
  pulses. `compositor` is an x/y counter plus a priority choice for each pixel.

## 3. Datapaths

**`stroke`: curve.**
- Each outline point is `x = (w0·p0 + w1·p1 + w2·p2 + w3·p3) >> 10`, and the same for y.
- The 4 × 8 table of Catmull-Rom weights is worked out at elaboration time by a VHDL function.
  The weights are exact integers that sum to 2 · 8³ = 1024, so the only rounding is the final
  arithmetic shift (floor).

**`inflate_mask`: inside test.**
- It uses the even-odd crossing test, with the divide multiplied out:
  `(gx − xi)(yj − yi)` is compared with `(xj − xi)(gy − yi)`. This means the test needs no
  divider.
- The cell size is a power of two (`shift`), so a grid position is `x0 + (i << shift)`. No
  multiplier is needed there either.

**`inflate_height`: height field.**
- It uses a 2-3 chamfer distance: 2 for a straight step and 3 for a diagonal one, in two raster
  passes over the grid. This is a cheap approximation of the true distance to the edge.
- The height is `h = 6 · √(e · 2^(shift+31))`, where `e = max(d − 3, 0)`. This gives a dome-shaped
  height of about 6√(distance in px), in Q16.16.
- **Alternative rejected:** the exact distance to the outline. It would need about 256 edge
  distances and a square root for every grid vertex.

**`normals_gen`: normals.**
- For each triangle, it takes the edge vectors `u = b − a` and `w = c − a` (in Q4) and computes
  `n = u × w` (6 multiplies) and `|n| = √(n·n)`.
- Each component is then `(n_k << 10) / |n|`, which needs 3 divides.
- The normals are computed **once per shape** (Q21). Each frame, `tri_setup` only rotates them,
  so there is no square root or shading divide per frame. This took the per-frame square root
  (about 1.1 ms for 3,358 triangles) out of the vertical-blanking budget.

**`transform`: vertices.**
- It rotates about Y, then about X (4 `fmul` each), then translates.
- It rejects vertices closer than `NEAR_Z = 64 px`, then projects: `sx = (x << 9) / z`. The focal
  length is 512, so the multiply is a shift.

**`tri_setup`: triangles.**
1. It computes the signed area (a 2D cross product) and skips triangles with zero area.
2. If the area is negative, it swaps corners 1 and 2 so every triangle is counter-clockwise, and
   records this in the `flip` bit.
3. It clips the line and column range to the screen.
4. It works out the depth plane by Cramer's rule: `dzdx = (dz1·dy2 − dz2·dy1) / area`, and the same
   for `dzdy`.
5. It shades: rotate the normal, take `|n·L|`, then `shade = 64 + 191·|n·L| / 2^18`, clamped to 255.
   The result is multiplied by the object colour and packed into RGB686.

**`line_renderer`: pixels.**
- In `S_SPAN`, it computes the three edge functions and the depth at the first pixel. This step
  uses multiplies.
- After that, each pixel only **adds** a constant step to each of the 3 edge values and to the
  depth.
- A pixel is drawn if all 3 edge values are ≥ 0 and the pixel is either not yet covered or this
  triangle is nearer.

**`compositor`: priority.**
- The order is cursor crosshair, then point dot, then object, then camera.
- It uses the same handshake as Lab 5's `filters`: on `pixel_req`, it sends the address to both
  the frame buffer and the line buffer. The data comes back 1 clock later and the chosen pixel is
  registered, which is well inside the 4-clock pixel period.
- The 32 placed points are kept in registers, so all 32 can be compared in parallel on every
  pixel. A RAM can only be read one word at a time.

## 4. Arithmetic: number formats and overflow

### 4.1 Formats

We kept **Q16.16 in 32 bits** (Q5) for all geometry, the same as the C model, so the two can be
compared bit for bit. Each stored value was then narrowed to the width it was measured to need,
plus a margin. The measurements came from the C model over 11 test shapes and 32 angles each.

| Value | Format | Bits | Measured range | Stored in |
|---|---|---|---|---|
| Rotated x, y, z | Q16.16 signed | 32 | ±19.9 M (±304 px) | registers |
| sin / cos | Q16.16 signed | 18 in the ROM, sign-extended to 32 | ±1.0 | `sin_rom` (256 entries per turn) |
| Height h | Q16.16 signed | 24 | 0 … 88 px | grid RAM |
| Depth z | Q16.16 signed | 27 | 209 … 815 px | vertex store, line buffers |
| Depth slopes dzdx, dzdy | Q16.16 per px | 32 | needs 26 | triangle RAM |
| Screen x, y | integer px, signed | 12 | −162 … 643 | vertex store |
| Outline points | integer px, signed | 12 | | outline RAM |
| Unit normal (each component) | **Q2.10** signed | 12 | ±1.0 | normal RAM |
| Normal corner positions | **Q4** (1/16 px) | 27 | edges < 2¹² | `normals_gen` registers |
| Chamfer distance | unsigned, ½-cell units | 8 | | distance RAM |
| Colour | **RGB686** (R and B lose 2 bits) | 20 | | frame buffer, line buffers, triangle RAM |
| Edge functions | integer, signed | 32 | ±2,166 | `line_renderer` registers |

**Why these formats:**
- **RGB686.** 20 bits is exactly one M20K word. With 24 bits, the frame buffer would need 600
  blocks.
- **Q2.10 normals.** Ten fractional bits are enough for shading to 1/255, and the 12-bit fields
  keep the normal RAM at 36 bits per word.
- **27-bit depth.** It is the narrowest width that holds the measured depth range.
- **27-bit corners in `normals_gen`.** Narrowing the corner vectors to 27 bits lets each multiply
  fit on one 27 × 27 DSP block. The results are the same as with 48 bits, because the values never
  use the extra bits.
- **32-bit slopes.** We considered narrower Q8.16 slopes. They would have saturated on steep
  triangles and changed the output, so we kept 32 bits (Q7).

**Divider and square root.**
- `div_pipe` divides a **40-bit signed** numerator by a **32-bit signed** denominator, truncating
  toward zero like C's `/`. The largest measured divide was 36 bits ÷ 28 bits, so this leaves a
  4-bit margin.
- `sqrt_pipe` takes a 40-bit unsigned input and returns a 20-bit floor root.
- **Fixed-point multiply.** `fmul(a, b)` forms the 64-bit product and keeps bits 47..16. These are
  exactly the bits C keeps for `(int32)((int64)a * b >> 16)`, so the VHDL and C round the same
  way: toward −∞, through the arithmetic shift.

### 4.2 How overflow is handled

1. **Widths come from measurements, and the C model enforces them.** Every intermediate value in
   the C model goes through `CHECK_SBITS` / `CHECK_UBITS` at its VHDL width. The model stops with
   the file and line if a value does not fit. None of these checks fire on any test shape. As a
   test, we narrowed the depth to 25 bits, and the model stopped immediately at `transform.c:42`.
2. **Truncation wraps, as in C.** We use slices or `low_bits()` instead of `resize()`, because
   `numeric_std`'s `resize` keeps the sign bit when it shrinks a signed value, while a C cast
   wraps. If something did overflow, the VHDL and C would still agree, so the simulation would
   show it.
3. **Saturate or reject where the geometry can go out of range:**
   - The shade is clamped to 255.
   - The chamfer distance is clamped to 255.
   - The cursor stops at the screen edges.
   - The triangle line and column ranges are clipped to the screen.
   - Vertices behind the near plane (z < 64 px) are skipped. This also keeps the perspective
     divide away from tiny or negative denominators.
4. **Never divide by zero.** Zero-area triangles are dropped before their divide. Skipped vertices
   divide 0 by 1. (A divide by zero would return all ones, but no caller can reach it.)
5. **Capacity limits are checked:**
   - `tri_setup` stops writing triangles at `MAX_TRIS` (3,844).
   - `point_list` ignores a 33rd point and does not start a build with fewer than 3 points.
   - The collector counters have one count of headroom (see bug 3 in VERIFICATION.md).

## 5. Memories

All RAMs are instances of one `bram` entity: a simple dual-port RAM with one write port, one read
port, and a 1-clock registered read. **Each RAM is owned by its writer**, which exposes a read port
to later blocks (Q19). Read/write conflicts are prevented by scheduling in `render_ctrl`, not by
arbitration logic.

| Memory | Size (words × bits) | Written by | Read by | When rewritten |
|---|---|---|---|---|
| Camera frame buffer | 307,200 × 20 | `video_store` | `compositor` | every camera frame |
| Point RAM, plus a register copy | 32 × 20 | `point_list` | `stroke` (RAM), `compositor` (registers) | on each place |
| Outline | 256 × 24 | `stroke` | `inflate_mask` | build |
| Distance | 1,024 × 8 | `inflate_mask`, then `inflate_height` | `inflate_height` | build |
| Grid (inside bit + h) | 1,024 × 25 | `inflate_height` | `normals_gen`, `transform`, `tri_setup` | build |
| Normals | 2,048 × 36 | `normals_gen` | `tri_setup` | build |
| Sine ROM | 256 × 18 | (constant generated by the C model) | `frame_setup` | never |
| Vertex store (valid, sx, sy, z) | 2,048 × 52 | `transform` | `tri_setup`, `line_renderer` | every frame (vblank) |
| Triangle RAM ("slim" entries) | 3,844 × 115 | `tri_setup` | `line_renderer` | every frame (vblank) |
| Group boxes | 62 × 46, in registers | `tri_setup` collector | `line_renderer` | every frame (vblank) |
| Line buffers (ping-pong) | 2 × 640 × 48 | `line_renderer` | `compositor` | every line |

**Memory decisions:**

- **Slim triangle entries** (C-model decision 11). A full entry (6 corner coordinates, z0, x
  range, slopes, colour) is 222 bits. At that width, the triangle RAM alone needs about 46 M20K,
  and there were only 58 left. So each entry stores only what needs a divide to recompute (the
  slopes) and what allows a fast reject (`ymin`, `ymax`), plus a 13-bit **cell ID**
  (layer | j | i | half | flip). `line_renderer` rebuilds the 3 corner addresses from the cell ID
  and reads the corners from the vertex store.

  | Option | Entry | M20K | Problem |
  |---|---|---|---|
  | Full entries | 222 bits | ≈ 46 | Does not fit. |
  | Full entries, capped at 2,048 | 222 bits | ≈ 23 | Large shapes lose triangles. |
  | Slim, no line range | 81 bits | ≈ 18 | Every triangle needs 3 corner reads before it can be rejected, so raster time is ≈ 4× slower. |
  | **Slim + line range (chosen)** | **115 bits** | **≈ 24** | Raster time is 6–14% slower. |

- **Group boxes.** `tri_setup` emits triangles in grid order, so the triangles from one cell row of
  one surface sit next to each other in the RAM. Each of the 62 groups (31 rows × front/back) keeps
  a line range and a first/count pair in registers. For each line, `line_renderer` checks the 62
  boxes, and only then the triangles inside the groups that touch the line. In the C model this
  made rasterising 2–3.5 times faster, and it is what made the line deadline reachable.
- **Line buffers hold covered + colour + depth (48 bits), and the display clears each pixel as it
  reads it.** The buffer is therefore empty again by the time it is drawn into, with no 640-clock
  clear pass per line. The cost is about 3 extra M20K.
- **`bram` registers its read inside the process.** The Lab 5 version registered only the address.
  When a RAM's address came through a mux, Quartus could not prove what a read and a write of the
  same address on the same edge would return. It then built those RAMs out of flip-flops: about
  206,000 registers, more than twice the device. Moving the read inside the clocked process fixes
  the behaviour to "old data", and every RAM now maps to M20K. The frame buffer is also sized to
  640 × 480 words rather than 2¹⁹, which saves 4.4 Mbit.
- **Sine table as a generated VHDL constant** (`sin_table_pkg`, written by the C model), rather
  than a `.mif` file. It works in both ModelSim and Quartus with no file paths, and the values
  are identical to the C model's.

**Final fit (Agilex 5):**

| Resource | Used | Note |
|---|---|---|
| M20K | 347 / 358 (97%) | 300 for the frame buffer, 47 for the renderer |
| Block memory bits | 94% | |
| ALMs | 25,080 / 46,800 (54%) | |
| DSP blocks | 90 / 376 (24%) | |
| System clock Fmax | 100.26 MHz | Target is 100 MHz; met. |

## 6. Shared arithmetic units

| Unit | Chosen design | Alternatives considered | Why |
|---|---|---|---|
| Divider (`div_pipe`) | A **pipelined restoring divider**, one quotient bit per stage. It accepts a new divide every clock and gives the result 42 clocks later. A tag travels alongside each divide. **One** unit is shared by the build and per-frame stages. | (a) An iterative divider, about 64 clocks per divide. (b) Quartus `lpm_divide`. (c) One divider per user. | (a) About 6,000 divides per frame at 64 clocks each is about 390,000 clocks, against a 144,000-clock budget. (b) Direct instantiation of the old LPM IP was uncertain on Agilex 5 / Quartus Pro, and our ModelSim machine had no Intel libraries. Plain VHDL means we simulate exactly the code Quartus builds. (c) The divider is the largest block (≈ 2,000 ALMs and 3,500 registers), and its two users never run at the same time. |
| Square root (`sqrt_pipe`) | **Iterative** digit-by-digit: 20 clocks, no multiplier, one input at a time. Shared by `inflate_height` and `normals_gen`. | A pipelined square root like the divider, or Quartus `altsqrt`. | Square roots are only needed during a build, after we moved normals to build time (Q21). 20 clocks per root adds only a fraction of a millisecond, once per shape, so a pipeline would waste logic. |
| Multipliers | Inferred `*`, split across states where the path was too long. Operands narrowed to 27 bits where possible. | Sharing one multiplier across states, or narrowing all geometry to 18 bits. | DSP use is only 24%, so we did not need to share. Splitting states was the cheapest way to meet 100 MHz and kept the results bit-exact. |

Both units were checked against the C functions in Python over 300,000 random inputs, with no
differences.

## 7. Summary of the main decisions

| # | Decision | Chosen | Rejected | Main reason |
|---|---|---|---|---|
| Q1 | How the object is combined with the camera | Race the beam with 2 line buffers | Frame-buffer rendering | No memory for a second frame buffer. |
| Q2 | When per-frame setup runs | In vertical blanking, with a pipelined divider | Double-buffered vertex and triangle RAMs | No memory for the copies, and setup uses only 32% of the time. |
| Q5–Q7 | Number formats | Q16.16, narrowed per RAM to the measured width | Q8.16 slopes, 18-bit geometry | Bit-exact match with the C model; DSPs were not the limit. |
| Q11, Q23 | Divider | One shared, pipelined, plain-VHDL divider | Iterative divider, vendor IP, two dividers | Throughput, portability, area. |
| Q21 | Where normals are computed | Once per shape (Q2.10 unit normals) | Per frame, with a square root and a shade divide | Takes the square root out of vertical blanking. |
| Q22 | Line renderer speed | 1-clock pixels, 1-clock rejects, early exit | 2-clock pixels, full bounding-box scan | The first version missed the deadline (3,856 of 3,200 clocks). |
| C-11 | Triangle storage | Slim entries with a line range, plus group boxes | Full 222-bit entries | Fits in M20K, with only 6–14% more raster time. |
| Q17 | Missed line deadline | Show the part already drawn, and light a sticky LED | Stall, or blank the line | Degrades gracefully and is visible on the board. |
| Q16 | Rotation | Fixed spin with a fixed tilt | User-controlled rotation | Frames can be compared exactly with the C model. |
