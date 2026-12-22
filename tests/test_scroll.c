#include "FMScroll.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    FMScroll s={0};
    assert(!FMScrollMove(&s,12));
    FMScrollBegin(&s,44,98);
    assert(!FMScrollMove(&s,11.5));
    assert(FMScrollMove(&s,0.5)==1);
    assert(!FMScrollMove(&s,-5));
    assert(!FMScrollMove(&s,5));
    assert(!FMScrollMove(&s,-11));
    assert(FMScrollMove(&s,-1)==-1);
    assert(FMScrollMove(&s,1e9)==5);
    assert(FMScrollMove(&s,-1e9)==-5);
    assert(!FMScrollMove(&s,NAN));
    assert(s.x==44 && s.y==98);
    FMScrollEnd(&s);
    assert(!s.active && !s.carry && !FMScrollMove(&s,30));
    for (int direction=-1;direction<=1;direction+=2) {
        for (int count=12;count<=96;count*=2) {
            FMScrollBegin(&s,44,98);
            double legacy=0,modern=0,points=0;
            for (int i=0;i<count;++i) {
                int steps=FMScrollMove(&s,direction*96.0/count);
                legacy+=steps;
                modern+=FMScrollLines(steps);
                points+=FMScrollPoints(FMScrollLines(steps),0);
            }
            assert(legacy==8*direction && modern==legacy);
            assert(points==legacy*10 && FMScrollPoints(10,1)==10);
            assert(s.x==44 && s.y==98);
            FMScrollEnd(&s);
        }
    }
    FMScrollBegin(&s,1,2);
    assert(!FMScrollMove(&s,9));
    FMScrollBegin(&s,3,4);
    assert(!FMScrollMove(&s,3));
    assert(s.x==3 && s.y==4);
    puts("Scroll unit, cadence, reversal, target, partial motion, clamp and cancellation checks passed.");
}
