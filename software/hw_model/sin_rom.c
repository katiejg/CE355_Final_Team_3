#include <math.h>
#include <stdio.h>
#include "sin_rom.h"

#define PI 3.14159265358979323846
#define MIF_WIDTH 18

static fix rom[SIN_N];

// The only floating point in the model: it computes the ROM contents once.
void sin_rom_init(void) {
    for (int i = 0; i < SIN_N; i++)
        rom[i] = (fix)lround(sin(2.0 * PI * i / SIN_N) * ONE);
}

fix sin_rom(int a) { return rom[a & (SIN_N - 1)]; }
fix cos_rom(int a) { return rom[(a + SIN_N / 4) & (SIN_N - 1)]; }

int sin_rom_write_mif(const char *path) {
    FILE *fp = fopen(path, "w");
    if (!fp) { perror(path); return 1; }
    fprintf(fp, "-- sin_rom: sin(2*pi*addr/%d) in Q16.16, %d-bit two's complement\n",
            SIN_N, MIF_WIDTH);
    fprintf(fp, "WIDTH=%d;\nDEPTH=%d;\nADDRESS_RADIX=UNS;\nDATA_RADIX=HEX;\n\n",
            MIF_WIDTH, SIN_N);
    fprintf(fp, "CONTENT BEGIN\n");
    for (int i = 0; i < SIN_N; i++)
        fprintf(fp, "    %d : %05X;\n", i,
                (unsigned)rom[i] & ((1u << MIF_WIDTH) - 1));
    fprintf(fp, "END;\n");
    fclose(fp);
    return 0;
}
