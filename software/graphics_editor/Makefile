# Makefile for gp3d: software reference pipeline

CC      ?= cc
TARGET  := gp3d
BUILD   := build

# Every .c file in the directory is compiled, so adding stroke.c, raster.c,
# etc. later needs no Makefile changes.
SRCS := $(wildcard *.c)
OBJS := $(SRCS:%.c=$(BUILD)/%.o)
DEPS := $(OBJS:.o=.d)

CSTD     := -std=c99
WARN     := -Wall -Wextra -Wpedantic -Wshadow -Wconversion
CFLAGS   ?= -O2
CFLAGS   += $(CSTD) $(WARN) -MMD -MP
LDLIBS   := -lm

.PHONY: all debug run view clean help

all: $(TARGET)

# Debug build: no optimization, debug symbols, sanitizers.
debug: CFLAGS := -O0 -g3 -fsanitize=address,undefined -fno-omit-frame-pointer
debug: CFLAGS += $(CSTD) $(WARN) -MMD -MP
debug: LDFLAGS += -fsanitize=address,undefined
debug: clean $(TARGET)

$(TARGET): $(OBJS)
	$(CC) $(LDFLAGS) $^ $(LDLIBS) -o $@

$(BUILD)/%.o: %.c | $(BUILD)
	$(CC) $(CFLAGS) -c $< -o $@

$(BUILD):
	mkdir -p $@

# Run the program, then convert out.ppm to out.png if a converter exists.
# ALT: Use Python converter
# py -c "from PIL import Image; Image.open('out.ppm').save('out.png')"
run: $(TARGET)
	./$(TARGET)
	@if command -v convert >/dev/null 2>&1; then \
	    convert out.ppm out.png && echo "wrote out.png"; \
	elif command -v magick >/dev/null 2>&1; then \
	    magick out.ppm out.png && echo "wrote out.png"; \
	elif command -v pnmtopng >/dev/null 2>&1; then \
	    pnmtopng out.ppm > out.png && echo "wrote out.png"; \
	else \
	    echo "no PNG converter found; open out.ppm directly"; \
	fi

# Open the result (Linux: xdg-open, macOS: open).
view: run
	@if [ -f out.png ]; then F=out.png; else F=out.ppm; fi; \
	if command -v xdg-open >/dev/null 2>&1; then xdg-open $$F; \
	elif command -v open >/dev/null 2>&1; then open $$F; \
	else echo "open $$F manually"; fi

clean:
	rm -rf $(BUILD) $(TARGET) out.ppm out.png

help:
	@echo "make        build optimized binary"
	@echo "make debug  build with ASan/UBSan, no optimization"
	@echo "make run    build, run, convert output to PNG if possible"
	@echo "make view   run and open the image"
	@echo "make clean  remove build products and images"

# Pull in auto-generated header dependencies.
-include $(DEPS)
