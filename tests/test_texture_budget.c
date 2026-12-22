#include <assert.h>
#include <stdio.h>
#include "FMTextureBudget.h"
int main(void) {
    assert(FMShouldLimit(0,5800,3200,15,0));
    assert(FMShouldLimit(2,6144,2048,60,1));
    assert(!FMShouldLimit(0,8192,3200,4,0));
    assert(!FMShouldLimit(-1,6144,2300,4,0));
    assert(!FMShouldLimit(3,6144,2300,4,0));
    assert(!FMShouldLimit(4,6144,2300,4,0));
    assert(!FMShouldLimit(1,6144,2047,4,0));
    assert(!FMShouldLimit(1,6144,3100,61,0));
    assert(!FMShouldLimit(1,6144,3100,4,2));
    FMRelief state={0};
    assert(!FMPressureAction(&state,1800,10));
    assert(FMPressureAction(&state,1000,11)==1);
    assert(!FMPressureAction(&state,760,11.25));
    assert(FMPressureAction(&state,458,11.5)==2);
    assert(!FMPressureAction(&state,392,12));
    assert(FMPressureAction(&state,220,12.5)==2);
    assert(!FMPressureAction(&state,0,13));
    assert(!FMPressureAction(&state,1340,14));
    assert(FMPressureAction(&state,860,15)==1);
    FMRelief repeat={0};
    assert(FMPressureAction(&repeat,610,1)==2);
    for(int i=2;i<16;i++) assert(!FMPressureAction(&repeat,605,i));
    assert(FMPressureAction(&repeat,600,16)==2);
    assert(FMPressureAction(&repeat,470,16.25)==2);
    assert(FMPressureAction(&repeat,253,16.5)==2);
    assert(!FMPressureAction(&repeat,215,17));
    assert(FMPressureAction(&repeat,219,17.5)==2);
    assert(!FMPressureAction(&repeat,1250,18));
    assert(!FMPressureAction(&repeat,1250,18.75));
    assert(FMPressureAction(&repeat,1350,19)==3);
    assert(!FMPressureAction(&repeat,1340,21));
    assert(FMPressureAction(&repeat,980,23)==1);
    puts("Texture budget, timing and allocator pressure checks passed");
}
