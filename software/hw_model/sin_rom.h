// sin_rom -- sine lookup table; cos reads it a quarter turn ahead.
// Future VHDL: a ROM initialised from the .mif this module writes, so the
// hardware and this model use exactly the same values.
#ifndef SIN_ROM_H
#define SIN_ROM_H

#include "fixed.h"
#include "config.h"

void sin_rom_init(void);          // stands in for loading the ROM
fix  sin_rom(int angle);          // angle in steps of 2*pi / SIN_N
fix  cos_rom(int angle);

// Quartus memory init file: SIN_N words, 18-bit two's complement Q16.16
// (values run -65536..65536, which needs 18 bits). Returns 0 on success.
int  sin_rom_write_mif(const char *path);

// The same table as a VHDL package (sin_table_pkg) with a constant array, so
// the VHDL sin_rom needs no .mif file in simulation or synthesis.
int  sin_rom_write_vhdl(const char *path);

#endif
