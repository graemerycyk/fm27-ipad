#include "FMDotProduct.h"
typedef __uint128_t V;
#ifdef A12_FALLBACK
#ifdef __ARM_FEATURE_DOTPROD
#error Fallback must compile without native dot products
#endif
bool testA12Dot(uint32_t op,V v[32]) { return fmUDot4S(op,v); }
#else
#include <assert.h>
#include <stdio.h>
#include <arm_neon.h>
#include <string.h>
extern bool testA12Dot(uint32_t,V[32]);

static uint64_t state=0x37f61a07a981b49dULL;
static uint64_t number(void) {
    state^=state<<13;
    state^=state>>7;
    state^=state<<17;
    return state;
}

int main(void) {
    V v[32]={0}, compare[32];
    v[1]=~(V)0; v[0]=~(V)0; v[2]=~(V)0;
    assert(testA12Dot(0x6e809422u,v));
    for(int lane=0;lane<4;lane++)assert((uint32_t)(v[2]>>(32*lane))==260099);
    // Confirm that each byte within a group only contributes to its own lane.
    for (unsigned pos=0;pos<16;pos++) {
        v[1]=(V)253<<(pos*8); v[0]=~(V)0; v[2]=0;
        assert(testA12Dot(0x6e809422,v));
        assert(v[2]==((V)(253*255)<<(32*(pos/4))));
    }
    for (unsigned i=0;i<32;i++) {
        V high=number();
        v[i]=(high<<64)|number();
    }
    for(unsigned m=0;m<32;m++)for(unsigned n=0;n<32;n++)for(unsigned d=0;d<32;d++) {
        uint32_t op=0x6e809400u|(m<<16)|(n<<5)|d;
        memcpy(compare,v,sizeof v);
        compare[d]=(V)vdotq_u32((uint32x4_t)v[d],(uint8x16_t)v[n],(uint8x16_t)v[m]);
        assert(testA12Dot(op,v));
        assert(memcmp(v,compare,sizeof v)==0);
        v[d]^=number();
    }
    memcpy(compare,v,sizeof v);
    const uint32_t unrelated[]={0x4e809422u,0x2e809422u,0x6fa0e822u,0xce000000u,0xd503201fu,0};
    for(unsigned i=0;i<sizeof unrelated/sizeof *unrelated;++i) {
        assert(!testA12Dot(unrelated[i],v));
        assert(memcmp(v,compare,sizeof v)==0);
    }
    puts("A12 UDOT fallback matched native hardware for 32,768 register combinations, all lanes and overflow. Other forms declined.");
}
#endif
