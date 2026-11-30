CC     ?= cc
CFLAGS ?= -O2
CFLAGS += -std=c99 -Wall -Wextra -MMD -MP
LDLIBS  = -lm

TARGET = model
BUILD  = build
SRCS   = $(wildcard *.c)
OBJS   = $(SRCS:%.c=$(BUILD)/%.o)

POINTS ?= points/blob.txt

.PHONY: all run view mif dump clean

all: $(TARGET)

$(TARGET): $(OBJS)
	$(CC) $^ $(LDLIBS) -o $@

$(BUILD)/%.o: %.c | $(BUILD)
	$(CC) $(CFLAGS) -c $< -o $@

$(BUILD):
	mkdir -p $@

# make run POINTS=points/l_shape.txt
run: $(TARGET)
	mkdir -p frames
	./$(TARGET) $(POINTS)

# Opens every frame in Preview; arrow keys step through the animation.
view: run
	open frames/*.ppm

# Sine ROM contents for the VHDL
mif: $(TARGET)
	./$(TARGET) --mif sin_rom.mif

# Reference data for the VHDL testbenches (VHDL status, Q20), plus the sine
# table package. One folder per shape: tb_data/<shape>/ (inputs points.hex,
# grid.hex, normals.hex are committed; the rest stays local for compare.py).
#   make dump                       every shape in points/, frames 0 4 8 12 16
#   make dump SHAPES="square star"  just these
#   make dump FRAMES="0 8"          other frames (0..31, 11.25 degrees each)
RENDER3D = ../../vhdl/render3d
SHAPES  ?= $(basename $(notdir $(wildcard points/*.txt)))
FRAMES  ?= 0 4 8 12 16
comma := ,
empty :=
space := $(empty) $(empty)
dump: $(TARGET)
	mkdir -p frames
	./$(TARGET) --vhdl-sin $(RENDER3D)/sin_table_pkg.vhd
	@for s in $(SHAPES); do \
	    mkdir -p $(RENDER3D)/tb_data/$$s; \
	    printf '%-9s ' $$s; \
	    ./$(TARGET) --dump $(RENDER3D)/tb_data/$$s --frames $(subst $(space),$(comma),$(FRAMES)) points/$$s.txt | head -1 || exit 1; \
	done

clean:
	rm -rf $(BUILD) $(TARGET) frames frame.hex sin_rom.mif

-include $(OBJS:.o=.d)
