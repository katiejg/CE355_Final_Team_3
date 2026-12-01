#!/bin/sh
# run_all.sh -- every testbench for every shape in ../vhdl/render3d/tb_data/.
# Run from sim/ on the ModelSim machine, then commit and push sim/out/.
#
#     ./run_all.sh                 all shapes
#     ./run_all.sh square star     just these
#
# Per shape: tb_shape_builder, tb_frame_setup for frames 0 4 8 12 16, and
# tb_render3d (saves those 5 frames). About 2 minutes per shape.
FRAMES="0 4 8 12 16"
cd "$(dirname "$0")" || exit 1
SHAPES="$*"
[ -z "$SHAPES" ] && SHAPES=$(ls ../vhdl/render3d/tb_data)

for s in $SHAPES; do
    echo "=== $s"
    vsim -c -do "do render3d.do tb_shape_builder $s" > /dev/null || echo "  tb_shape_builder FAILED (see out/$s/tb_shape_builder.log)"
    for f in $FRAMES; do
        vsim -c -do "do render3d.do tb_frame_setup $s -gFRAME=$f" > /dev/null || echo "  tb_frame_setup frame $f FAILED"
    done
    vsim -c -do "do render3d.do tb_render3d $s" > /dev/null || echo "  tb_render3d FAILED (see out/$s/tb_render3d.log)"
    grep -h "slowest line\|missed\|Fatal" out/$s/tb_render3d.log | sed 's/^# \*\* [A-Za-z]*: /  /'
done
# whole system (keys -> point list -> render3d), shape blob8
if [ -z "$*" ] || echo " $* " | grep -q " blob8 "; then
    echo "=== system (blob8)"
    vsim -c -do "do render3d.do tb_image_processor blob8" > /dev/null || echo "  tb_image_processor FAILED (see out/blob8/tb_image_processor.log)"
    grep -h "missed\|Fatal\|placed" out/blob8/tb_image_processor.log | sed 's/^# \*\* [A-Za-z]*: /  /'
fi
echo "done -- commit and push sim/out/"
