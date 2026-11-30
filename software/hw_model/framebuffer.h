// framebuffer -- 640x480 words of RGB686, like bram.vhd + pixel_pkg.vhd.
// Future VHDL: the existing bram (write port driven by raster's line
// buffer). The PPM/hex writers are software-only.
#ifndef FRAMEBUFFER_H
#define FRAMEBUFFER_H

#include <stdint.h>
#include "config.h"

typedef struct {
    uint32_t px[SCREEN_H][SCREEN_W];      // 20-bit RGB686 words, addr = y*640 + x
    uint8_t  covered[SCREEN_H][SCREEN_W]; // 1 where the object was drawn. In
                                          // VHDL this is the line buffer's
                                          // flag the compositor uses to pick
                                          // object vs camera.
} Framebuffer;

// Same bit layout as pack686 / unpack686 in pixel_pkg.vhd:
//   [19:14] = R[7:2]   [13:6] = G[7:0]   [5:0] = B[7:2]
uint32_t pack686(uint32_t rgb888);
uint32_t unpack686(uint32_t word);     // 6-bit channels widened by replication

void fb_write_row(Framebuffer *fb, int y, const uint32_t row[SCREEN_W],
                  const uint8_t covered[SCREEN_W]);

// Software only. PPM shows the RGB686 loss, like the real display would.
int fb_write_ppm(const Framebuffer *fb, const char *path);
// One 5-hex-digit word per line, in address order, for the VHDL testbench.
int fb_write_hex(const Framebuffer *fb, const char *path);

#endif
