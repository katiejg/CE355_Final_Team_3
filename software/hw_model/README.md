# Hardware-structured software model

The full pipeline in C, with one file per future VHDL entity. User-placed
points go through Katie's inflate method to become a filled, shaded 3D shape.
All geometry is integer or Q16.16 fixed point, so each file can be translated
to VHDL directly and its output compared bit for bit. The float reference this
is based on is [`../graphics_editor/gp3d.c`](../graphics_editor/gp3d.c).

```
make run                              # Katie's blob -> frames/000..031.ppm + frame.hex
make run POINTS=points/l_shape.txt    # any file of "x y" lines, up to 32 points
make view                             # run, then open the frames in Preview
make mif                              # sin_rom.mif for the VHDL sine ROM
```

Scope, status, run commands and open decisions are tracked in
[`sw-hw-model-status.md`](sw-hw-model-status.md).

## Pipeline

```
 once per shape (when points change)                every frame
┌───────────────┐  ┌────────┐  ┌─────────┐      ┌───────────┐  ┌───────────┐  ┌────────┐  ┌─────────────┐
│ vertex_buffer │─▶│ stroke │─▶│ inflate │─────▶│ transform │─▶│ tri_setup │─▶│ raster │─▶│ framebuffer │
│ ≤32 points    │  │ curve  │  │ heights │      │ rotate +  │  │ triangle  │  │ line   │  │ RGB686      │
└───────────────┘  └────────┘  └─────────┘      │ project   │  │ RAM       │  │ z-buf  │  └─────────────┘
        ▲                                       └───────────┘  └───────────┘  └────────┘
  cursor_control.vhd                                  ▲
  (x, y, place)                                    sin_rom
```

## Modules

| File | Future VHDL entity | In → out | Storage | Arithmetic |
|---|---|---|---|---|
| `config.h` | constants package | — | — | — |
| `fixed.h` | fixed-point package + `isqrt` unit | — | — | `isqrt64`: shifts/adds, 1 bit per clock |
| `vertex_buffer.c` | vertex register file | `cursor_x`, `cursor_y`, `place` → 32 points + count | 32 × 20 bits | none |
| `stroke.c` | curve generator | points → ≤256 outline points | weight ROM 8 × 4 | 4 multiply-adds per point, exact integer weights |
| `inflate.c` | inflate FSM | outline → 32 × 32 inside mask + heights | 2 grid RAMs (1024 words) | inside test: 2 mults per edge; chamfer: adds/mins; heights: `isqrt` |
| `sin_rom.c` | sine ROM | angle → sin, cos | 256 × 18 bits (`sin_rom.mif`) | none |
| `transform.c` | vertex pipeline | grid + angles → screen x, y, depth | 2 × 1024 vertices | 6 mults, 3 adds, 2 divides per vertex |
| `tri_setup.c` | triangle setup FSM | screen vertices → slim triangle entries + 62 group boxes | ≤3844 × ~99 bits; 62 × ~42 bits | per triangle: 2 divides (depth slopes), 1 `isqrt` + 1 divide (shade) |
| `raster.c` | scanline rasterizer | groups → triangles → corners (from vertex store) → one row at a time | 640 depth + 640 colour (line buffers) | per line: group + triangle range checks; per pixel: 3 edge + 1 depth accumulator, compares |
| `framebuffer.c` | existing `bram` + `pixel_pkg` | rows → RGB686 frame | 640 × 480 × 20 bits | `pack686` / `unpack686` |
| `main.c` | top level + control FSM | — | — | — |

## Design choices made (and why they differ from `gp3d.c`)

| `gp3d.c` (float) | Here | Why |
|---|---|---|
| Grid cell size = any float | 32 × 32 grid, cell = power of 2 px | Fixed memory size; cell maths is a shift |
| Inside test divides | Multiplied-out comparison | No divider in the inner loop |
| Exact distance to each segment (divide + sqrt per segment per cell) | 2-pass chamfer distance on the grid (adds/mins), then one `isqrt` per vertex | 8 neighbour checks per cell instead of up to 256 segments, no per-segment divides or sqrts |
| Front/back surfaces leave an open seam | Edge vertices get height 0 | Closed shape, no holes in side views |
| Orthographic projection | Perspective (`FOCAL = CAM_DIST`, so 1:1 when facing the camera) | Matches the earlier model; costs a divider |
| Full-screen float z-buffer | One-line z-buffer, scanline order | Full z-buffer (~4.9 Mbit) doesn't fit beside the frame buffer |
| Depth from barycentric weights (3 divides per pixel) | Depth plane slopes set up once per triangle | No per-pixel divides |
| Shade with float `sqrt` | Integer normal, `isqrt`, one divide per triangle | Same look, integer only |

## Open questions for the VHDL

- **Raster speed.** Group boxes let each line skip whole cell rows of
  triangles: ~2.2 ms for the blob, ~8 ms for the biggest square (measured,
  100 MHz, check pass only), against a 16.7 ms frame. Details and the memory
  trade-offs are in [`sw-hw-model-status.md`](sw-hw-model-status.md).
- **Tearing.** There is only room for one frame buffer, so redrawing while it
  is displayed can tear. Options: draw only during vertical blanking, or
  accept it.
- **Grid resolution.** 32 × 32 makes the edges visibly blocky. A 64 × 64 grid
  is 4× the triangles and setup RAM.
- **Divider.** `transform` (2 per vertex) and `tri_setup` (3 per triangle)
  share the same division shape (64-bit / 32-bit), so a single pipelined or
  iterative divider could serve both.
