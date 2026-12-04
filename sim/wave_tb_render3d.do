# wave_tb_render3d.do -- signals for report waveforms 2 and 3. Loaded
# automatically by render3d.do in GUI mode. Save just frame 0 to keep it short:
#     vsim -do "do render3d.do tb_render3d blob -gSAVE_LAST=0"
#
# Waveform 2 (race the beam): zoom to ~2 line periods (64 us) in the middle
#   of the frame. Each line: ls_any pulses, the renderer goes busy drawing
#   line y+1 into buffer rsel while HDMI reads line y from disp_sel (the
#   other buffer), and goes idle again well before the next ls_any.
# Waveform 3 (frame setup in vblank): zoom to the rising edge of frame_sync.
#   render_ctrl goes S_WAIT_VB -> S_SETUP (fs_start) -> fs_done -> S_LINE0
#   (line0 draws line 0) long before frame_sync falls again.
onerror {resume}
set T /tb_render3d
set D /tb_render3d/dut
add wave -divider "HDMI timing"
add wave            $T/clock
add wave            $T/frame_sync
add wave            $T/pixel_req
add wave            $T/pixel_valid
add wave -divider "render_ctrl (per frame)"
add wave            $D/u_ctrl/state
add wave            $D/obj_en
add wave            $D/fs_start
add wave            $D/fs_done
add wave            $D/line0
add wave -radix unsigned $D/ry
add wave -divider "line_renderer (per line)"
add wave -label "line_start (ls_any)" $D/ls_any
add wave -label "line_y"  -radix unsigned $D/ly_any
add wave            $D/u_lines/state
add wave -label "busy"    $D/lr_busy
add wave -label "drawing buffer (rsel)"  $D/u_lines/rsel
add wave -label "display buffer (disp_sel)" $D/disp_sel
add wave -label "pixel write"  $D/u_lines/p_valid
add wave -label "pixel x"      -radix unsigned $D/u_lines/p_x
add wave            $D/missed
add wave -divider "testbench line timer"
add wave -radix unsigned $T/worst_line
add wave -radix unsigned $T/worst_line_y
configure wave -signalnamewidth 1
