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
# Or everything, every shape:  ./run_all.sh
#
# -c = no GUI. The testbenches do NOT check anything; they only write their
# results to sim/out/<shape>/ (commit and push it):
#     <tb>[_<generic>].log                  full transcript, compile errors included
#     grid.hex, normals.hex                 tb_shape_builder
#     verts_fNN.hex, tris_fNN.hex, groups_fNN.hex    tb_frame_setup
#     render3d_fNN.ppm                      tb_render3d (+ slowest line in its log)
#
# Inputs come from ../vhdl/render3d/tb_data/<shape>/ (points.hex, grid.hex,
# normals.hex -- committed). No C runs on this machine.
#
# Comparison happens later, on a machine with the C model:
#     cd software/hw_model && make dump      (C results, kept local)
#     python3 sim/compare.py
#
# Simulation uses plain-VHDL models of the divider and square root
# (../vhdl/render3d/sim_models/), so no Quartus or Intel libraries are needed
# and plain ModelSim works. Quartus synthesis uses the real IP wrappers
# (div_pipe.vhd -> lpm_divide, sqrt_pipe.vhd -> altsqrt) instead.

# Arguments arrive as $1, $2, $3: testbench, then shape and/or -g generics
set tb    tb_shape_builder
set shape blob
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
onerror {quit -code 1 -f}
onbreak {quit -f}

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
    $R/sim_models/div_pipe_sim.vhd \
    $R/sim_models/sqrt_pipe_sim.vhd \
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
    $R/tb/tb_util.vhd \
    $R/tb/tb_shape_builder.vhd \
    $R/tb/tb_frame_setup.vhd \
    $R/tb/tb_render3d.vhd

eval vsim -gDATA=../vhdl/render3d/tb_data/$shape/ -gOUT_DIR=$outdir/ $extra work.$tb
# numeric_std warns whenever a combinational process sees an unset ('X') RAM
# output between clock edges (thousands per run, never used). Silence them so
# real messages stand out; results are checked by compare.py anyway.
set NumericStdNoWarnings 1
run -all
quit -f
