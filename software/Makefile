CC     ?= cc
CFLAGS ?= -O2 -std=c99 -Wall -Wextra
LDLIBS  = -lm

TARGET = model
OUT    = out.ppm
HEX    = frame.hex

.PHONY: all run view clean

all: $(TARGET)

$(TARGET): main.c
	$(CC) $(CFLAGS) -o $@ $< $(LDLIBS)

run: $(TARGET)
	./$(TARGET)

view: run
	open $(OUT)

clean:
	rm -f $(TARGET) $(OUT) $(HEX)
