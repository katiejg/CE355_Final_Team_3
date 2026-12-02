# Synthesis
- Top-level entity: **draw_system.vhd**
- Device: **A5ED013BB32AE4SCS** (Agilex 5) — needs **Quartus Prime Pro**
- Timing constraints: **syn/draw.sdc** — copied from Lab 5
  (`syn/image_processor.sdc`), adapted for the new ports
- PLL: **syn/VIDEO_PLL.ip** — copied unchanged from Lab 5 (`syn/VIDEO_PLL.ip`)
- VHDL version: **VHDL-2008** (Assignments → Settings → Compiler Settings →
  VHDL Input → VHDL 2008). The render3d code uses `process (all)`.
- No vendor IP besides `VIDEO_PLL`: the 3D renderer's divider and square
  root are plain VHDL (decision Q23), so nothing else has to be generated.

## Source files (compile order)

Board / camera / display (existing):
```
vhdl/pixel_pkg.vhd
vhdl/bram.vhd
vhdl/d8m/*.v  vhdl/d8m/*.qip       (D8M camera bridge, Verilog)
vhdl/d8m.vhd
vhdl/video_store.vhd
vhdl/hdmi.vhd
syn/VIDEO_PLL/VIDEO_PLL.qip        (PLL IP)
```
3D renderer (`vhdl/render3d/`, packages first):
```
render_pkg.vhd  fixed_pkg.vhd  sin_table_pkg.vhd
div_pipe.vhd  sqrt_pipe.vhd  sin_rom.vhd
stroke.vhd  inflate_mask.vhd  inflate_height.vhd  normals_gen.vhd  shape_builder.vhd
transform.vhd  tri_setup.vhd  frame_setup.vhd
line_renderer.vhd  compositor.vhd  render_ctrl.vhd  render3d.vhd
```
Input and top level:
```
vhdl/cursor_control.vhd
vhdl/point_list.vhd
vhdl/image_processor.vhd
vhdl/draw_system.vhd
```
Do **not** add: `vhdl/render3d/tb/*` (testbenches) or
`vhdl/render3d/tb_data/*` (test data) -- simulation only.

## Pin Assignment

New or changed ports on `draw_system` (all buttons active low):

| Port | Direction | Board | Pin | Use |
|---|---|---|---|---|
| `keys_n[0]` | in | KEY0 | PIN_BW59 | cursor down |
| `keys_n[1]` | in | KEY1 | PIN_CA59 | cursor up |
| `keys_n[2]` | in | KEY2 | PIN_CF71 | cursor right |
| `keys_n[3]` | in | KEY3 | PIN_CH71 | cursor left |
| `keys_n[4]` | in | SW0 | PIN_BM62 | place a point (flip down, then up) |
| `done_n` | in | SW1 | PIN_BP62 | build the 3D shape (flip down, then up) |
| `feat_sw_n[0]` | in | SW2 | PIN_BH62 | colour, low bit (down = 1; read on done) |
| `feat_sw_n[1]` | in | SW3 | PIN_BH59 | colour, high bit: 00 green, 01 blue, 10 red, 11 purple |
| `feat_sw_n[2]` | in | SW4 | PIN_BM59 | puffiness, low bit (read on done) |
| `feat_sw_n[3]` | in | SW5 | PIN_BK59 | puffiness, high bit: 00 normal, 01 flat, 10 puffy, 11 extra flat |
| `feat_sw_n[4]` | in | SW6 | PIN_BU62 | move: bob + breathe (down = on, live) |
| `reset_n` | in | reset button | PIN_BM78 | reset: clears the points |
| `led_missed` | out | LED0 | PIN_CC71 | on = a line ran out of drawing time |

All 1.2-V (I/O bank 2A). Pins and the KEY/SW arrangement follow Lab 4
(`keys_n[4:0]`, `reset_n`), Lab 2 (`sw`, `led`) and Lab 6 (`leds`).
Plus the existing clock, D8M, HDMI and I2C ports: same pins as Lab 5's
`syn/image_processor.qsf`.

## What to check after the first compile

1. **Timing Analyzer:** setup and hold slack >= 0 on the 100 MHz clock.
   Most likely to fail (see `vhdl/3d-render-vhdl-status.md`, Known risks):
   `normals_gen` S_CROSS / S_NORM, `tri_setup` S_SHADE1, `line_renderer`
   S_SPAN, `inflate_mask` S_EDGES. Fix: split that state in two.
2. **Fitter resource summary:** M20K (frame buffer ~300 of 358; renderer
   estimated ~41–44 more), DSP blocks, ALMs, registers.
