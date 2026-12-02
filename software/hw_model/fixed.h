// fixed.h -- Q16.16 fixed point, integer square root, and width checks.
// Future VHDL: a package (types + functions); isqrt64 becomes the Quartus
// altsqrt IP (VHDL status, Q9).
#ifndef FIXED_H
#define FIXED_H

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

// ---- VHDL width checks (VHDL status, Q12) ----
// Each check marks a place where a value enters a fixed-width VHDL signal.
// If it doesn't fit, the model stops and names the value, so an overflow
// shows up here before it shows up in hardware.
#define CHECK_SBITS(name, v, bits) check_sbits(name, (int64_t)(v), bits, __FILE__, __LINE__)
#define CHECK_UBITS(name, v, bits) check_ubits(name, (uint64_t)(v), bits, __FILE__, __LINE__)

static inline void check_sbits(const char *name, int64_t v, int bits,
                               const char *file, int line) {
    int64_t m = (int64_t)1 << (bits - 1);
    if (v < -m || v >= m) {
        fprintf(stderr, "%s:%d: %s = %lld doesn't fit in %d signed bits\n",
                file, line, name, (long long)v, bits);
        exit(2);
    }
}

static inline void check_ubits(const char *name, uint64_t v, int bits,
                               const char *file, int line) {
    if (bits < 64 && v >= ((uint64_t)1 << bits)) {
        fprintf(stderr, "%s:%d: %s = %llu doesn't fit in %d unsigned bits\n",
                file, line, name, (unsigned long long)v, bits);
        exit(2);
    }
}

// Q16.16: 16 integer bits, 16 fraction bits, two's complement.
typedef int32_t fix;
#define FRAC 16
#define ONE  (1 << FRAC)
#define I2F(i) ((fix)(i) * ONE)

// 32x32 -> 64-bit product, drop 16 fraction bits. >> on a negative value is
// an arithmetic shift (rounds toward -inf), same as shift_right() on signed.
static inline fix fmul(fix a, fix b) {
    return (fix)(((int64_t)a * b) >> FRAC);
}

// floor(sqrt(v)), bit by bit: only shifts, adds and compares, so it maps
// directly to an iterative hardware unit (32 iterations for a 64-bit input).
static inline uint32_t isqrt64(uint64_t v) {
    uint64_t r = 0, bit = (uint64_t)1 << 62;
    while (bit > v) bit >>= 2;
    while (bit) {
        if (v >= r + bit) { v -= r + bit; r = (r >> 1) + bit; }
        else              { r >>= 1; }
        bit >>= 2;
    }
    return (uint32_t)r;
}

#endif
