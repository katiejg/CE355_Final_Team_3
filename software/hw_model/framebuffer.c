#include <stdio.h>
#include <string.h>
#include "framebuffer.h"

uint32_t pack686(uint32_t rgb) {
    uint32_t r = (rgb >> 16) & 0xFF, g = (rgb >> 8) & 0xFF, b = rgb & 0xFF;
    return ((r >> 2) << 14) | (g << 6) | (b >> 2);
}

uint32_t unpack686(uint32_t w) {
    uint32_t r6 = (w >> 14) & 0x3F, g8 = (w >> 6) & 0xFF, b6 = w & 0x3F;
    uint32_t r = (r6 << 2) | (r6 >> 4);     // 63 -> 255, as expand6 does
    uint32_t b = (b6 << 2) | (b6 >> 4);
    return (r << 16) | (g8 << 8) | b;
}

void fb_write_row(Framebuffer *fb, int y, const uint32_t row[SCREEN_W],
                  const uint8_t covered[SCREEN_W]) {
    memcpy(fb->px[y], row, sizeof fb->px[y]);
    memcpy(fb->covered[y], covered, sizeof fb->covered[y]);
}

int fb_write_ppm(const Framebuffer *fb, const char *path) {
    FILE *fp = fopen(path, "wb");
    if (!fp) { perror(path); return 1; }
    fprintf(fp, "P6\n%d %d\n255\n", SCREEN_W, SCREEN_H);
    for (int y = 0; y < SCREEN_H; y++)
        for (int x = 0; x < SCREEN_W; x++) {
            uint32_t c = unpack686(fb->px[y][x]);
            unsigned char rgb[3] = { (unsigned char)(c >> 16),
                                     (unsigned char)(c >> 8),
                                     (unsigned char)c };
            fwrite(rgb, 1, 3, fp);
        }
    fclose(fp);
    return 0;
}

int fb_write_hex(const Framebuffer *fb, const char *path) {
    FILE *fp = fopen(path, "w");
    if (!fp) { perror(path); return 1; }
    for (int y = 0; y < SCREEN_H; y++)
        for (int x = 0; x < SCREEN_W; x++)
            fprintf(fp, "%05X\n", (unsigned)fb->px[y][x]);
    fclose(fp);
    return 0;
}
