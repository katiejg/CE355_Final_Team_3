# wave_tb_cursor_control.do -- signals for report waveform 1 (debounce +
# hold-to-repeat). Loaded automatically by render3d.do in GUI mode:
#     vsim -do "do render3d.do tb_cursor_control"
# Times are shortened in this testbench: debounce 4, hold 200, repeat 50 clocks.
onerror {resume}
add wave -divider "inputs"
add wave            /tb_cursor_control/clock
add wave            /tb_cursor_control/reset
add wave -label "KEY right (keys_n(2))" /tb_cursor_control/keys_n(2)
add wave -divider "debounce"
add wave -label "synchronised"   /tb_cursor_control/dut/keys_sync(2)
add wave -label "debounce count" -radix unsigned /tb_cursor_control/dut/key_cnt
add wave -label "stable (debounced)" /tb_cursor_control/dut/keys_stable(2)
add wave -label "click"          /tb_cursor_control/dut/keys_click(2)
add wave -divider "move / repeat FSM"
add wave            /tb_cursor_control/dut/state
add wave -radix unsigned /tb_cursor_control/dut/hold_cnt
add wave -radix unsigned /tb_cursor_control/dut/repeat_cnt
add wave -divider "outputs"
add wave -radix unsigned /tb_cursor_control/cursor_x
add wave -radix unsigned /tb_cursor_control/cursor_y
add wave            /tb_cursor_control/place
add wave -radix unsigned /tb_cursor_control/moves
configure wave -signalnamewidth 1
