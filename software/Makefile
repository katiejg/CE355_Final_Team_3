CC     ?= cc
CFLAGS ?= -O2 -std=c99 -Wall -Wextra
LDLIBS  = -lm

TARGET = model
FRAMES = frames
HEX    = frame.hex

.PHONY: all run view clean

all: $(TARGET)

$(TARGET): main.c
	$(CC) $(CFLAGS) -o $@ $< $(LDLIBS)

run: $(TARGET)
	mkdir -p $(FRAMES)
	./$(TARGET)

# Opens every frame in Preview; arrow keys step through the animation.
view: run
	open $(FRAMES)/*.ppm

clean:
	rm -rf $(TARGET) $(FRAMES) $(HEX) out.ppm
