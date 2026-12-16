// SPDX-License-Identifier: Apache-2.0
// TCDM fixtures are defined by test_range.py. The first two vectors start
// at independent offsets so each 32-bit stream can begin on the high half.
#include "gmacs_range.h"
#if BITS == 32
typedef float real;
#define RANGE __riscv_gmacs_range_f32
#else
typedef double real;
#define RANGE __riscv_gmacs_range_f64
#endif
extern uint32_t indices[];
extern real values[], target[], scale;
extern uint32_t golden[];

int main(void) {
    // These calls must not issue any command or narrow a bad address.
    if (RANGE(0, 0, 0, 0, 0)) return 1;
    if (RANGE(target, indices, values, scale, 65537) != -1) return 2;
    if (RANGE(target, (const uint32_t *)0x11fffc, values, scale, 2) != -1) return 3;
    if (RANGE(target, indices, (const real *)0x120000, scale, 1) != -1) return 4;
    if (RANGE((real *)0x100002, indices, values, scale, 1) != -1) return 5;
    // Back-to-back ranges and repeated targets in later batches check that
    // every update sees the last store. One range may have many batches.
    for (unsigned n = 1; n <= 512 / BITS + 1; n++)
        if (RANGE(target, indices, values, scale, n)) return 6;
    if (RANGE(target, indices, values, scale, 37)) return 7;
    if (RANGE(target, indices, values, scale, 37)) return 8;
    // Compare the entire array (including untouched slots) bit-for-bit.
    const uint32_t *actual = (const uint32_t *)target;
    for (unsigned k = 0; k < 128 * sizeof(real) / 4; ++k)
        if (actual[k] != golden[k]) return 9;
    return 0;
}
