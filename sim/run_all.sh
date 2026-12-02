#!/bin/sh
# run_all.sh -- every testbench for every shape in ../vhdl/render3d/tb_data/.
# Run from sim/ on the ModelSim machine, then commit and push sim/out/.
#
#     ./run_all.sh                  all shapes, everything (~15-20 min)
#     ./run_all.sh square star      just these shapes
#     ./run_all.sh --quick          skip the slow tb_render3d image runs:
#                                   cursor test, tb_shape_builder +
#                                   tb_frame_setup for every shape, then the
#                                   full-system test (~3-4 min)
#     ./run_all.sh --system         only the cursor and full-system tests (~2 min)
#
# Per shape: tb_shape_builder, tb_frame_setup for frames 0 4 8 12 16, and
# tb_render3d (saves those 5 frames, about 2 minutes per shape). Then the
# whole system (tb_image_processor) on blob8.
FRAMES="0 4 8 12 16"
cd "$(dirname "$0")" || exit 1

MODE=full
case "$1" in
    --quick)  MODE=quick;  shift ;;
    --system) MODE=system; shift ;;
esac
SHAPES="$*"
[ -z "$SHAPES" ] && SHAPES=$(ls ../vhdl/render3d/tb_data)

# cursor_control (self-checking, a few seconds)
if [ -z "$*" ]; then
    echo "=== cursor"
    vsim -c -do "do render3d.do tb_cursor_control" > /dev/null || echo "  tb_cursor_control FAILED (see out/cursor/tb_cursor_control.log)"
    grep -h "tb_cursor_control: \|FAIL:\|Fatal" out/cursor/tb_cursor_control.log | sed 's/^# \*\* [A-Za-z]*: /  /'
fi

if [ "$MODE" != system ]; then
    for s in $SHAPES; do
        echo "=== $s"
        vsim -c -do "do render3d.do tb_shape_builder $s" > /dev/null || echo "  tb_shape_builder FAILED (see out/$s/tb_shape_builder.log)"
        for f in $FRAMES; do
            vsim -c -do "do render3d.do tb_frame_setup $s -gFRAME=$f" > /dev/null || echo "  tb_frame_setup frame $f FAILED"
        done
        if [ "$MODE" = full ]; then
            vsim -c -do "do render3d.do tb_render3d $s" > /dev/null || echo "  tb_render3d FAILED (see out/$s/tb_render3d.log)"
            grep -h "slowest line\|missed\|Fatal" out/$s/tb_render3d.log | sed 's/^# \*\* [A-Za-z]*: /  /'
        fi
    done
fi

# whole system (keys -> point list -> render3d), shape blob8
if [ -z "$*" ] || echo " $* " | grep -q " blob8 "; then
    echo "=== system (blob8)"
    vsim -c -do "do render3d.do tb_image_processor blob8" > /dev/null || echo "  tb_image_processor FAILED (see out/blob8/tb_image_processor.log)"
    grep -h "missed\|Fatal\|placed" out/blob8/tb_image_processor.log | sed 's/^# \*\* [A-Za-z]*: /  /'
fi
echo "done -- commit and push sim/out/"
