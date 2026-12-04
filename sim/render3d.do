# render3d.do -- compile and run the 3D renderer testbenches in
# ModelSim or Questa (any edition; no Quartus needed).
#
# Run from the sim/ directory:
#     vsim -c -do "do render3d.do <testbench> [shape] [-gNAME=value]"
#
#     vsim -c -do "do render3d.do tb_shape_builder"                 (shape: blob)
#     vsim -c -do "do render3d.do tb_shape_builder square"
#     vsim -c -do "do render3d.do tb_frame_setup square -gFRAME=8"  (frame 0..31)
#     vsim -c -do "do render3d.do tb_render3d square"   (frames 0,4,8,12,16; long)
#     vsim -c -do "do render3d.do tb_render3d square -gSAVE_LAST=4" (frames 0,4)
#     vsim -c -do "do render3d.do tb_cursor_control"    (self-checking: PASS/FAIL
#                                in out/cursor/tb_cursor_control.log)
#     vsim -c -do "do render3d.do tb_image_processor"   (whole system: keys ->
#                                points -> done -> render; shape blob8)
# Or everything, every shape:  ./run_all.sh
#
# -c = no GUI. The testbenches do NOT check anything; they only write their
# results to sim/out/<shape>/ (commit and push it):
#     <tb>[_<generic>].log                  full transcript, compile errors included
#     grid.hex, normals.hex                 tb_shape_builder
#     verts_fNN.hex, tris_fNN.hex, groups_fNN.hex    tb_frame_setup
#     render3d_fNN.ppm                      tb_render3d (+ slowest line in its log)
#     system_fNN.ppm                        tb_image_processor
#
# Inputs come from ../vhdl/render3d/tb_data/<shape>/ (points.hex, grid.hex,
# normals.hex -- committed). No C runs on this machine.
#
# Comparison happens later, on a machine with the C model:
#     cd software/hw_model && make dump      (C results, kept local)
#     python3 sim/compare.py
#
# The divider and square root are plain VHDL (no vendor IP, decision Q23),
# so ModelSim simulates exactly the code Quartus synthesizes, and no
# Quartus or Intel libraries are needed here.

# Arguments arrive as $1, $2, $3: testbench, then shape and/or -g generics
set tb    tb_shape_builder
set shape blob
# the full-system test places points with the keys: needs an 8-px-grid shape
if {$argc >= 1 && $1 eq "tb_image_processor"} { set shape blob8 }
# the cursor test has no shape; its log goes to out/cursor/
if {$argc >= 1 && $1 eq "tb_cursor_control"} { set shape cursor }
set extra ""
if {$argc >= 1} { set tb $1 }
set rest {}
if {$argc >= 2} { lappend rest $2 }
if {$argc >= 3} { lappend rest $3 }
if {$argc >= 4} { lappend rest $4 }
foreach a $rest {
    if {[string match -g* $a]} { append extra " " $a } else { set shape $a }
}
set extra [string trim $extra]

# log everything to out/<shape>/<tb>[_<generic>].log; never hang on an error
set outdir out/$shape
file mkdir $outdir
set log $tb
if {$extra ne ""} { append log "_" [string map {-g "" = "" " " "_"} $extra] }
transcript file $outdir/$log.log
# batch (-c): quit at the end or on any error. GUI: stay open to look at waves.
if {[batch_mode]} {
    onerror {quit -code 1 -f}
    onbreak {quit -f}
} else {
    onbreak {resume}
}

if {[file exists work]} { vdel -lib work -all }
vlib work

set V ../vhdl
set R ../vhdl/render3d

# shared, then packages, then blocks in dependency order, then testbenches
vcom -2008 -work work \
    $V/pixel_pkg.vhd \
    $V/bram.vhd \
    $R/render_pkg.vhd \
    $R/fixed_pkg.vhd \
    $R/sin_table_pkg.vhd \
    $R/div_pipe.vhd \
    $R/sqrt_pipe.vhd \
    $R/sin_rom.vhd \
    $R/stroke.vhd \
    $R/inflate_mask.vhd \
    $R/inflate_height.vhd \
    $R/normals_gen.vhd \
    $R/shape_builder.vhd \
    $R/transform.vhd \
    $R/tri_setup.vhd \
    $R/frame_setup.vhd \
    $R/line_renderer.vhd \
    $R/compositor.vhd \
    $R/render_ctrl.vhd \
    $R/render3d.vhd \
    $V/video_store.vhd \
    $V/cursor_control.vhd \
    $V/point_list.vhd \
    $V/image_processor.vhd \
    $R/tb/tb_util.vhd \
    $R/tb/tb_shape_builder.vhd \
    $R/tb/tb_frame_setup.vhd \
    $R/tb/tb_render3d.vhd \
    $R/tb/tb_image_processor.vhd \
    $R/tb/tb_cursor_control.vhd

# GUI: keep internal signals visible for the wave window (vopt hides them)
set acc ""
if {![batch_mode]} { set acc "-voptargs=+acc" }
eval vsim $acc -gDATA=../vhdl/render3d/tb_data/$shape/ -gOUT_DIR=$outdir/ $extra work.$tb
# numeric_std warns whenever a combinational process sees an unset ('X') RAM
# output between clock edges (thousands per run, never used). Silence them so
# real messages stand out; results are checked by compare.py anyway.
set NumericStdNoWarnings 1
# GUI only: load wave_<tb>.do if there is one (signals for the report figures)
if {![batch_mode] && [file exists wave_$tb.do]} { do wave_$tb.do }
run -all
if {[batch_mode]} { quit -f }
if {![batch_mode]} { wave zoom full }
