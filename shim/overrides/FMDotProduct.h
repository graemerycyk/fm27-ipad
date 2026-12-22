#ifndef FM_DOT_PRODUCT_H
#define FM_DOT_PRODUCT_H
#include <stdint.h>
#include <stdbool.h>

// UDOT Vd.4S, Vn.16B, Vm.16B. Four independently wrapping 32-bit sums.
// The input registers can alias one another or the accumulator. Read before
// writing. This path runs in a signal handler and uses no runtime services.
static inline bool fmUDot4S(uint32_t op, __uint128_t v[32]) {
    if ((op & 0xffe0fc00u) != 0x6e809400u) return false;
    unsigned d=op & 31u, n=(op>>5)&31u, m=(op>>16)&31u;
    const __uint128_t lhs=v[n], rhs=v[m], acc=v[d];
    __uint128_t result=0;
    for (unsigned lane=0; lane<4; ++lane) {
        const unsigned shift=lane*32;
        uint32_t sum=(uint32_t)(acc>>shift);
        const uint32_t a=(uint32_t)(lhs>>shift), b=(uint32_t)(rhs>>shift);
        for (unsigned j=0;j<32;j+=8)
            sum+=((a>>j)&255u)*((b>>j)&255u);
        result|=(__uint128_t)sum<<shift;
    }
    v[d]=result;
    return true;
}
#endif
