// fixed.h -- Q16.16 fixed point and integer square root.
// Future VHDL: a package (types + functions); isqrt64 becomes its own
// iterative entity, one result bit per clock.
#ifndef FIXED_H
#define FIXED_H

#include <stdint.h>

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
