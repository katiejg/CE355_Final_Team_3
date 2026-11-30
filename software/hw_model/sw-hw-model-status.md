# SW-HW Model Status

Tracks the hardware-structured C model in `software/hw_model/` and its
conversion to VHDL. Edit the **Next steps** section at the bottom to say what
to do next.

Last updated: 2026-11-30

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

Run one: `make run POINTS=points/star.txt`, then `make view` to see the frames.

## Known issues

- **Blocky edges.** The 32 × 32 grid gives 16 px cells for a shape ~300 px
  wide, so outlines look stair-stepped.
- **Thin parts go flat.** Anything narrower than ~2 cells (star arms) has no
  room to inflate.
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

## Next steps

Write what you want done next here, in priority order:

- [ ]
- [ ]
- [ ]
