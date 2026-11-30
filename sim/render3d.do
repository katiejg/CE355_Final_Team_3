# render3d.do -- compile and run the 3D renderer testbenches in
# Questa/ModelSim - Intel FPGA Edition (decision Q13).
#
# Run from the sim/ directory:
#     vsim -c -do "do render3d.do tb_shape_builder"
#     vsim -c -do "do render3d.do tb_frame_setup"           (frame 0)
#     vsim -c -do "do render3d.do tb_frame_setup -gFRAME=4"  (frame 4)
#     vsim -c -do "do render3d.do tb_render3d"               (whole design, long)
#
# -c = no GUI. Output goes to sim/out/ (commit and push it for review):
#     out/<tb>[_<generic>].log    full transcript, compile errors included
#     out/render3d_f00.ppm, out/render3d_f04.ppm   frames tb_render3d saw
# Compare an image with the C model:  python3 compare_frame.py 0   (or 4)
#
# The testbenches read the C model's dumps from ../vhdl/render3d/tb_data/.
# Make them first:  cd software/hw_model && make dump
# (that also regenerates ../vhdl/render3d/sin_table_pkg.vhd).
#
# lpm (divider) and altera_mf (square root) come precompiled with the Intel
# edition of Questa; -L points vsim at them.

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
    $R/tb/tb_util.vhd \
    $R/tb/tb_shape_builder.vhd \
    $R/tb/tb_frame_setup.vhd \
    $R/tb/tb_render3d.vhd

eval vsim -L lpm -L altera_mf $extra work.$tb
run -all
quit -f
