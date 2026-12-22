#ifndef FM_BUFFER_STATS_H
#define FM_BUFFER_STATS_H
// Include once in AppKit_RuntimeHooks.m. Requested bytes are logical lengths.
// Metal backing can include alignment, and no-copy can wrap existing memory.
// None of these totals measure unique physical residency.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <os/lock.h>
#include <stdint.h>
#include <stdio.h>

enum FMBufferOrigin { FMBufferLength, FMBufferBytes, FMBufferNoCopy, FMBufferKinds };
enum { FMBufferThreshold=1024*1024 };
typedef struct {
    uint64_t allocations, live, requested, peak, largest, backing;
} FMBufferBucket;
typedef struct {
    FMBufferBucket all, kind[FMBufferKinds];
} FMBufferSnapshot;
static FMBufferSnapshot fmBuffers;
static bool fmBuffersChanged;
static os_unfair_lock fmBufferLock=OS_UNFAIR_LOCK_INIT;
static char fmBufferKey;
static _Thread_local unsigned fmBufferDepth;

static void fmBufferIncrement(FMBufferBucket *b,uint64_t bytes,uint64_t backing) {
    b->allocations++;
    b->live++;
    b->requested+=bytes;
    b->backing+=backing;
    if (b->requested>b->peak) b->peak=b->requested;
    if (bytes>b->largest) b->largest=bytes;
}
static void fmBufferDecrement(FMBufferBucket *b,uint64_t bytes,uint64_t backing) {
    b->live--;
    b->requested-=bytes;
    b->backing-=backing;
}

// The buffer owns this token. The token contains no object references,
// data pointers, labels, callbacks or metal resources.
@interface FMBufferToken : NSObject {
@public
    uint64_t bytes, backing;
    enum FMBufferOrigin kind;
}
@end
@implementation FMBufferToken
- (void)dealloc {
    if (!bytes) return;
    os_unfair_lock_lock(&fmBufferLock);
    fmBufferDecrement(&fmBuffers.all,bytes,backing);
    fmBufferDecrement(&fmBuffers.kind[kind],bytes,backing);
    fmBuffersChanged=true;
    os_unfair_lock_unlock(&fmBufferLock);
}
@end

// Some implementations forward a creation selector into a second one.
// Attribute the result to the outer caller. Small requests skip even TLS.
static inline void fmBufferBegin(NSUInteger len) {
    if (len>=FMBufferThreshold) fmBufferDepth++;
}
static inline void fmBufferEnd(__unsafe_unretained id<MTLBuffer> result,NSUInteger len,
                              enum FMBufferOrigin origin) {
    if (len<FMBufferThreshold || --fmBufferDepth || !result ||
        objc_getAssociatedObject(result,&fmBufferKey)) return;
    FMBufferToken *token=[FMBufferToken new];
    if (!token) return;
    token->kind=origin;
    token->bytes=len;
    token->backing=result.allocatedSize;
    os_unfair_lock_lock(&fmBufferLock);
    fmBufferIncrement(&fmBuffers.all,len,token->backing);
    fmBufferIncrement(&fmBuffers.kind[origin],len,token->backing);
    fmBuffersChanged=true;
    os_unfair_lock_unlock(&fmBufferLock);
    objc_setAssociatedObject(result,&fmBufferKey,token,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static bool fmSnapshotBuffers(FMBufferSnapshot *out) {
    os_unfair_lock_lock(&fmBufferLock);
    bool changed=fmBuffersChanged;
    if (changed) *out=fmBuffers;
    fmBuffersChanged=false;
    os_unfair_lock_unlock(&fmBufferLock);
    return changed;
}
__attribute__((visibility("hidden"))) void FMReportBufferAllocations(void) {
    FMBufferSnapshot v;
    if (!fmSnapshotBuffers(&v)) return;
    const double mib=1048576.0;
#define FM_BUCKET(b) (unsigned long long)(b).allocations,(unsigned long long)(b).live, \
    (b).requested/mib,(b).peak/mib,(b).largest/mib,(b).backing/mib
#define FM_ROW "%llu/%llu/%.2f/%.2f/%.2f/%.2f"
    fprintf(stderr,"FM27 buffers >=1MiB allocations/liveCount/liveMiB/peakMiB/largestMiB/backingMiB "
                   "all=" FM_ROW " length=" FM_ROW " bytes=" FM_ROW " noCopy=" FM_ROW "\n",
            FM_BUCKET(v.all),FM_BUCKET(v.kind[FMBufferLength]),FM_BUCKET(v.kind[FMBufferBytes]),
            FM_BUCKET(v.kind[FMBufferNoCopy]));
#undef FM_ROW
#undef FM_BUCKET
}
#endif
