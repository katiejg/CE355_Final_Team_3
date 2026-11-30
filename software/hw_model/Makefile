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
# table package. make dump POINTS=points/star.txt for another shape.
RENDER3D = ../../vhdl/render3d
dump: $(TARGET)
	mkdir -p frames $(RENDER3D)/tb_data
	./$(TARGET) --vhdl-sin $(RENDER3D)/sin_table_pkg.vhd
	./$(TARGET) --dump $(RENDER3D)/tb_data $(POINTS)

clean:
	rm -rf $(BUILD) $(TARGET) frames frame.hex sin_rom.mif

-include $(OBJS:.o=.d)
