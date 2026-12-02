CC     ?= cc
CFLAGS ?= -O2 -std=c99 -Wall -Wextra
LDLIBS  = -lm

TARGET = model
FRAMES = frames
HEX    = frame.hex

AXIS  ?= y

.PHONY: all run view live clean

all: $(TARGET)

$(TARGET): main-3d.c
	$(CC) $(CFLAGS) -o $@ $< $(LDLIBS)

run: $(TARGET)
	mkdir -p $(FRAMES)
	./$(TARGET)

# Opens every frame in Preview; arrow keys step through the animation.
view: run
	open $(FRAMES)/*.ppm

# Spins one cube forever in the terminal (needs ~80x30). Ctrl-C to stop.
#   make live AXIS=y | AXIS=x | AXIS=xy
live: $(TARGET)
	./$(TARGET) live $(AXIS)

clean:
	rm -rf $(TARGET) $(FRAMES) $(HEX) out.ppm
