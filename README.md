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

## VHDL Files
Every block is one VHDL file. A block inside another is instantiated by it.
Solid arrows carry data; dotted arrows are control or shared units.

```mermaid
flowchart LR
    cam((camera)) --> D8M
    keys((buttons<br/>switches)) --> CC
    HDMI --> mon((monitor))

    subgraph DS["draw_system.vhd (top level)"]
        D8M["d8m.vhd"]
        HDMI["hdmi.vhd"]

        subgraph IP["image_processor.vhd"]
            VS["video_store.vhd"]
            FB["bram.vhd<br/>(frame buffer)"]
            CC["cursor_control.vhd"]
            PL["point_list.vhd"]

            subgraph R3["render3d.vhd"]
                RC["render_ctrl.vhd"]
                DIV["div_pipe.vhd"]

                subgraph SB["shape_builder.vhd (+ 5 bram.vhd)"]
                    ST["stroke.vhd"]
                    IM["inflate_mask.vhd"]
                    IH["inflate_height.vhd"]
                    NG["normals_gen.vhd"]
                    SQ["sqrt_pipe.vhd"]
                end

                subgraph FS["frame_setup.vhd (+ 2 bram.vhd)"]
                    SR["sin_rom.vhd"]
                    TR["transform.vhd"]
                    TS["tri_setup.vhd"]
                end

                LR["line_renderer.vhd<br/>(+ 2 bram.vhd)"]
                CO["compositor.vhd"]
            end
        end
    end

    D8M -->|pixels| VS --> FB -->|camera| CO
    CC -->|place| PL -->|points| ST
    CC -->|cursor| CO
    PL -->|points| CO
    ST -->|outline| IM -->|inside mask| IH -->|heights| NG
    IH -->|heights| TR
    NG -->|normals| TS
    SR -->|sin, cos| TR -->|vertices| TS
    TR -->|vertices| LR
    TS -->|triangles| LR -->|line buffer| CO -->|pixels| HDMI
    HDMI -.->|pixel_req| CO

    IH -.- SQ
    NG -.- SQ
    NG -.- DIV
    TR -.- DIV
    TS -.- DIV
    RC -.->|build| SB
    RC -.->|setup| FS
    RC -.->|line 0| LR
```

Also used:
- **Packages:** `pixel_pkg.vhd` (camera/HDMI pixel formats), `render_pkg.vhd`
  (renderer sizes and types), `fixed_pkg.vhd` (fixed-point maths),
  `sin_table_pkg.vhd` (sine table, made by the C model).
- **Not VHDL:** `d8m.vhd` uses the D8M Verilog files in `vhdl/d8m/`, and the
  clocks come from the PLL IP `syn/VIDEO_PLL.ip`, both instantiated in
  `draw_system.vhd`.

# Synthesis Sources
Add these to the Quartus project:

| Directory | What | Use |
|---|---|---|
| `vhdl/` | top level (`draw_system.vhd`), camera, HDMI, cursor, point list | ✅ all `.vhd` files in this folder |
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
| Colour (low bit) | `feat_sw_n[0]` | switch 2 | PIN_BH62 | Lab 2 `sw[2]` |
| Colour (high bit) | `feat_sw_n[1]` | switch 3 | PIN_BH59 | Lab 2 `sw[3]` |
| Puffiness (low bit) | `feat_sw_n[2]` | switch 4 | PIN_BM59 | Lab 2 `sw[4]` |
| Puffiness (high bit) | `feat_sw_n[3]` | switch 5 | PIN_BK59 | Lab 2 `sw[5]` |
| Move (bob + breathe) | `feat_sw_n[4]` | switch 6 | PIN_BU62 | Lab 2 `sw[6]` |
| Reset (clears all points) | `reset_n` | reset button | PIN_BM78 | every lab |

- **Directions** use the same buttons as Lab 4's panning (KEY3 left, KEY2
  right, KEY1 up, KEY0 down).
- **Cursor:** each press moves it 8 px. Holding a button repeats after 0.4 s,
  then every 40 ms. It starts in the centre of the screen.
- **Switches act as buttons:** keep switches 0 and 1 **up**. Flip one down
  and back up to place a point (switch 0) or build the shape (switch 1).
  The action happens when the switch goes down. A switch that is already
  down when reset is released does nothing until it is flipped up and down.
- **Points:** up to 32. Building needs at least 3. The red dots disappear
  once the shape is built. The next point you place starts a new shape (the
  current one stays on screen until you build the new one).
- **Feature switches** (down = on, read as levels, not flips):
  - **Colour, switches 3 and 2:** 00 green, 01 blue, 10 red, 11 purple.
  - **Puffiness, switches 5 and 4:** 00 normal, 01 flat, 10 puffy, 11 extra flat.
  - Colour and puffiness are read when you build, so each shape keeps its own.
    To change the current shape, set the switches and flip done again.
  - **Move, switch 6:** the shape bobs up and down and gently grows and
    shrinks, about every 2 seconds. Takes effect right away.

| Output | Port | Board output | Pin | Same as |
|---|---|---|---|---|
| A line ran out of drawing time (debug; should stay off) | `led_missed` | LED 0 | PIN_CC71 | Lab 2 `led[0]`, Lab 6 `leds[0]` |

The other 8 switches and 9 LEDs are unused.
