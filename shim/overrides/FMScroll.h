// AppKit's discrete scroll units are lines. Core Graphics point fields
// have their own unit. Keep the FM24 gesture distance and direction.
#ifndef FM_SCROLL_H
#define FM_SCROLL_H
#include <math.h>
typedef struct {
    double carry;
    double x;
    double y;
    int active;
} FMScroll;

static inline void FMScrollBegin(FMScroll *s, double x, double y) {
    *s = (FMScroll){ .x=x, .y=y, .active=1 };
}

static inline void FMScrollEnd(FMScroll *s) { *s=(FMScroll){0}; }

static inline int FMScrollMove(FMScroll *s, double dy) {
    if (!s->active || !isfinite(dy)) return 0;
    const double perLine=12.0;
    double total=s->carry+dy;
    const double lines=trunc(total/perLine);
    s->carry=fmod(total,perLine);
    // Do not queue a long tail after a flick or a stale input report.
    return lines > 5 ? 5 : (lines < -5 ? -5 : (int)lines);
}
static inline double FMScrollLines(int steps) { return steps; }
static inline double FMScrollPoints(double lines, int precise) {
    return precise ? lines : lines*10.0;
}
#endif
