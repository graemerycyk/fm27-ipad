#pragma once
#include <stdbool.h>
#include <stdint.h>

enum { FMTargetMip = 3, FMStartupWindow = 60 };
static inline bool FMShouldLimit(int32_t level, uint64_t physicalMiB, uint64_t freeMiB,
                                 double age, unsigned writes) {
    return physicalMiB > 0 && physicalMiB <= 7168 && freeMiB >= 2048 &&
        age >= 0 && age <= FMStartupWindow && writes < 2 && level >= 0 && level < FMTargetMip;
}

// A steady match can spend thousands of seconds below 640 MiB.
// Sweep on the way down, on a new low, or after a large working set unloads.
typedef struct {
    bool early,low;
    uint64_t previous;
    double last,recover;
} FMRelief;
static inline unsigned FMPressureAction(FMRelief *s, uint64_t available, double now) {
    if (!available) return 0;
    if (s->low && available >= 1024) {
        s->low=false;
        s->recover=now+1.0;
    }
    if (s->recover) {
        if (available<1024) s->recover=0;
        else if (now>=s->recover) {
            s->recover=0;
            s->early=false;
            s->last=now;
            s->previous=available;
            return 3;
        }
    }
    if (available>=1280) s->early=false;
    if (available>=1024) return 0;
    if (available<640) {
        bool falling = !s->low || s->previous>=available+96 ||
                       (s->previous>=256 && available<256);
        double delay=falling ? 0.0 : available<256 ? 1.0 : 15.0;
        if (s->low && now-s->last<delay) return 0;
        s->last=now;
        s->early=s->low=true;
        s->previous=available;
        return 2;
    }
    if (s->early) return 0;
    s->early=true;
    return 1;
}
