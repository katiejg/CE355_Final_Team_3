## To-do
- [x] Run `./run_all.sh --quick` (block tests + full-system test): all match
- [ ] Run full `./run_all.sh` (refresh `render3d_fNN` images, optional)
- [ ] Test Quartus compile: timing + resources
- [ ] Pin assignments in Quartus (see Board Controls below)
- [ ] Tune spin speed / cursor / colour

# Draw in 3D
Satviki Madaan, Katie Jiang
Final Project for COMP_ENG 355 (Fall 2026)

# System Architecture
![Initial Design Architecture](./docs/assets/diagram.svg)

# Synthesis Sources
Add these to the Quartus project:

| Directory | What | Use |
|---|---|---|
| `vhdl/` | top level (`draw_system.vhd`), camera, HDMI, cursor, point list | ✅ all except `overlay.vhd` and `draw_system_tb.vhd` |
| `vhdl/render3d/` | 3D renderer | ✅ all `.vhd` files in this folder |
| `vhdl/d8m/` | D8M camera bridge (Verilog) | ✅ all `.v` files |
| `vhdl/render3d/tb/` | testbenches | ❌ simulation only |
| `vhdl/render3d/tb_data/` | C model test data | ❌ simulation only |

Compile order and settings: [`docs/SYNTHESIS.md`](docs/SYNTHESIS.md).

# Board Controls
Pins come from our earlier labs on the same board (Agilex 5, I/O bank 2A,
1.2-V). The board has 4 push-buttons plus a reset button, so the two extra
inputs go on switches, the same way Lab 4 put its 5th input (`keys_n[4]`)
on switch 0. All inputs are active low and debounced in the design.

| Control | Port | Board input | Pin | Same as |
|---|---|---|---|---|
| Move cursor down | `keys_n[0]` | push-button | PIN_BW59 | Lab 4/5 `keys_n[0]` |
| Move cursor up | `keys_n[1]` | push-button | PIN_CA59 | Lab 4/5 `keys_n[1]` |
| Move cursor right | `keys_n[2]` | push-button | PIN_CF71 | Lab 4 `keys_n[2]` |
| Move cursor left | `keys_n[3]` | push-button | PIN_CH71 | Lab 4 `keys_n[3]` |
| Place a point | `keys_n[4]` | switch 0 | PIN_BM62 | Lab 4 `keys_n[4]`, Lab 2 `sw[0]` |
| Build the 3D shape (done) | `done_n` | switch 1 | PIN_BP62 | Lab 2 `sw[1]` |
| Reset (clears all points) | `reset_n` | reset button | PIN_BM78 | every lab |

- **Directions** use the same buttons as Lab 4's panning (KEY3 left, KEY2
  right, KEY1 up, KEY0 down).
- **Cursor:** each press moves it 8 px. Holding a button repeats after 0.4 s,
  then every 40 ms. It starts in the centre of the screen.
- **Switches act as buttons:** keep switches 0 and 1 **up**. Flip one down
  and back up to place a point (switch 0) or build the shape (switch 1).
  The action happens when the switch goes down.
- **Points:** up to 32. Building needs at least 3. You can add more points
  after a build and build again.

| Output | Port | Board output | Pin | Same as |
|---|---|---|---|---|
| A line ran out of drawing time (debug; should stay off) | `led_missed` | LED 0 | PIN_CC71 | Lab 2 `led[0]`, Lab 6 `leds[0]` |

The other 8 switches and 9 LEDs are unused.
