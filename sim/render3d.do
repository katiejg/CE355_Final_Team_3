# render3d.do -- compile and run the 3D renderer testbenches in
# ModelSim or Questa (any edition; no Quartus needed).
#
# Run from the sim/ directory:
#     vsim -c -do "do render3d.do tb_shape_builder"
#     vsim -c -do "do render3d.do tb_frame_setup"           (frame 0)
#     vsim -c -do "do render3d.do tb_frame_setup -gFRAME=4"  (frame 4)
#     vsim -c -do "do render3d.do tb_render3d"               (whole design, long)
#
# -c = no GUI. The testbenches do NOT check anything; they only write their
# results to sim/out/ (commit and push it):
#     out/<tb>[_<generic>].log             full transcript, compile errors included
#     out/grid.hex, out/normals.hex        tb_shape_builder
#     out/verts_fNN.hex, tris_fNN.hex, groups_fNN.hex    tb_frame_setup
#     out/render3d_f00.ppm, render3d_f04.ppm             tb_render3d
#
# Inputs come from ../vhdl/render3d/tb_data/ (points.hex, grid.hex,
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

# "do render3d.do <tb> [generic]": Questa passes these as $1, $2
set tb    tb_shape_builder
set extra ""
if {$argc >= 1} { set tb $1 }
if {$argc >= 2} { set extra $2 }

# log everything to out/<tb>[_<generic>].log; never hang at the prompt on an error
file mkdir out
set log $tb
if {$extra ne ""} { append log "_" [string map {-g "" = ""} $extra] }
transcript file out/$log.log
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

eval vsim $extra work.$tb
run -all
quit -f
