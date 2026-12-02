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

## Full Pin Assignment

Pin assignments were derived primarily from Lab 5 (hdmi, camera, mipi). Inputs and LED pin assignments were found from Lab 3. 

| Port | FPGA Pin | I/O Standard | Description |
|---|---|---|---|
| clk_50 | BM71 | 1.2-V | 50 MHz board clock |
| reset_n | BM78 | 1.2-V | CPU reset button |
| keys_n[0] | BW59 | 1.2-V | KEY0: move cursor down |
| keys_n[1] | CA59 | 1.2-V | KEY1: move cursor up |
| keys_n[2] | CF71 | 1.2-V | KEY2: move cursor right |
| keys_n[3] | CH71 | 1.2-V | KEY3: move cursor left |
| keys_n[4] | BM62 | 1.2-V | Slide switch 0: place vertex |
| done_n | BP62 | 1.2-V | Slide switch 1: done signal |
| led_missed | CC71 | 1.2-V | LED 0 (for debugging) |
| hdmi_tx_clk | CH59 | 1.2-V | HDMI transmitter pixel clock |
| hdmi_tx_hs | BR109 | 3.3-V LVCMOS | HDMI horizontal sync |
| hdmi_tx_vs | BE107 | 3.3-V LVCMOS | HDMI vertical sync |
| hdmi_tx_de | BK109 | 3.3-V LVCMOS | HDMI data enable |
| hdmi_tx_d[0] | CD134 | 3.3-V LVCMOS | HDMI pixel data bit 0 |
| hdmi_tx_d[1] | CD135 | 3.3-V LVCMOS | HDMI pixel data bit 1 |
| hdmi_tx_d[2] | CG134 | 3.3-V LVCMOS | HDMI pixel data bit 2 |
| hdmi_tx_d[3] | CG135 | 3.3-V LVCMOS | HDMI pixel data bit 3 |
| hdmi_tx_d[4] | CH132 | 3.3-V LVCMOS | HDMI pixel data bit 4 |
| hdmi_tx_d[5] | CF132 | 3.3-V LVCMOS | HDMI pixel data bit 5 |
| hdmi_tx_d[6] | CF128 | 3.3-V LVCMOS | HDMI pixel data bit 6 |
| hdmi_tx_d[7] | CK134 | 3.3-V LVCMOS | HDMI pixel data bit 7 |
| hdmi_tx_d[8] | CL125 | 3.3-V LVCMOS | HDMI pixel data bit 8 |
| hdmi_tx_d[9] | CF121 | 3.3-V LVCMOS | HDMI pixel data bit 9 |
| hdmi_tx_d[10] | CF118 | 3.3-V LVCMOS | HDMI pixel data bit 10 |
| hdmi_tx_d[11] | BU118 | 3.3-V LVCMOS | HDMI pixel data bit 11 |
| hdmi_tx_d[12] | BR118 | 3.3-V LVCMOS | HDMI pixel data bit 12 |
| hdmi_tx_d[13] | CA118 | 3.3-V LVCMOS | HDMI pixel data bit 13 |
| hdmi_tx_d[14] | BW118 | 3.3-V LVCMOS | HDMI pixel data bit 14 |
| hdmi_tx_d[15] | CL128 | 3.3-V LVCMOS | HDMI pixel data bit 15 |
| hdmi_tx_d[16] | CL130 | 3.3-V LVCMOS | HDMI pixel data bit 16 |
| hdmi_tx_d[17] | CK125 | 3.3-V LVCMOS | HDMI pixel data bit 17 |
| hdmi_tx_d[18] | CK128 | 3.3-V LVCMOS | HDMI pixel data bit 18 |
| hdmi_tx_d[19] | BF111 | 3.3-V LVCMOS | HDMI pixel data bit 19 |
| hdmi_tx_d[20] | BH109 | 3.3-V LVCMOS | HDMI pixel data bit 20 |
| hdmi_tx_d[21] | BE115 | 3.3-V LVCMOS | HDMI pixel data bit 21 |
| hdmi_tx_d[22] | BF115 | 3.3-V LVCMOS | HDMI pixel data bit 22 |
| hdmi_tx_d[23] | BU109 | 3.3-V LVCMOS | HDMI pixel data bit 23 |
| hdmi_tx_int | BE111 | 3.3-V LVCMOS | HDMI transmitter interrupt (active low) |
| hdmi_i2c_scl | BF120 | 3.3-V LVCMOS | HDMI transmitter I2C clock |
| hdmi_i2c_sda | BH118 | 3.3-V LVCMOS | HDMI transmitter I2C data |
| mipi_pixel_clk | BE43 | 3.3-V LVCMOS | D8M camera pixel clock |
| mipi_pixel_d[0] | BF40 | 3.3-V LVCMOS | D8M pixel data bit 0 |
| mipi_pixel_d[1] | BK28 | 3.3-V LVCMOS | D8M pixel data bit 1 |
| mipi_pixel_d[2] | BM31 | 3.3-V LVCMOS | D8M pixel data bit 2 |
| mipi_pixel_d[3] | BM28 | 3.3-V LVCMOS | D8M pixel data bit 3 |
| mipi_pixel_d[4] | BP31 | 3.3-V LVCMOS | D8M pixel data bit 4 |
| mipi_pixel_d[5] | BR31 | 3.3-V LVCMOS | D8M pixel data bit 5 |
| mipi_pixel_d[6] | BU28 | 3.3-V LVCMOS | D8M pixel data bit 6 |
| mipi_pixel_d[7] | BU31 | 3.3-V LVCMOS | D8M pixel data bit 7 |
| mipi_pixel_d[8] | BW28 | 3.3-V LVCMOS | D8M pixel data bit 8 |
| mipi_pixel_d[9] | BR22 | 3.3-V LVCMOS | D8M pixel data bit 9 |
| mipi_pixel_hs | BR19 | 3.3-V LVCMOS | D8M line sync |
| mipi_pixel_vs | BM22 | 3.3-V LVCMOS | D8M frame sync |
| mipi_refclk | BF36 | 3.3-V LVCMOS | 20 MHz reference clock to the MIPI bridge |
| mipi_cs_n | BM19 | 3.3-V LVCMOS | MIPI bridge chip select (active low) |
| mipi_reset_n | BK19 | 3.3-V LVCMOS | MIPI bridge reset (active low) |
| mipi_i2c_scl | CK2 | 3.3-V LVCMOS | MIPI bridge I2C clock |
| mipi_i2c_sda | CJ2 | 3.3-V LVCMOS | MIPI bridge I2C data |
| camera_i2c_scl | BF25 | 3.3-V LVCMOS | Camera sensor I2C clock |
| camera_i2c_sda | CF9 | 3.3-V LVCMOS | Camera sensor I2C data |
| camera_pwdn_n | BH19 | 3.3-V LVCMOS | Camera sensor power-down (active low) |

## What to check after the first compile

1. **Timing Analyzer:** setup and hold slack >= 0 on the 100 MHz clock.
   Most likely to fail (see `vhdl/3d-render-vhdl-status.md`, Known risks):
   `normals_gen` S_CROSS / S_NORM, `tri_setup` S_SHADE1, `line_renderer`
   S_SPAN, `inflate_mask` S_EDGES. Fix: split that state in two.
2. **Fitter resource summary:** M20K (frame buffer ~300 of 358; renderer
   estimated ~41–44 more), DSP blocks, ALMs, registers.
