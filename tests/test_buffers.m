// No GPU or real buffer data. The fake resource tracks deallocation and rejects
// any attempt to access its contents.
#include "FMBufferStats.h"
#include <assert.h>
#include <stdatomic.h>
static atomic_uint frees;
@interface TestResource : NSObject
@property(nonatomic) NSUInteger allocatedSize;
@end
@implementation TestResource
- (void *)contents { abort(); }
- (void)dealloc { atomic_fetch_add(&frees,1); }
@end

static void track(TestResource *object, NSUInteger bytes, enum FMBufferOrigin kind) {
    fmBufferBegin(bytes);
    fmBufferEnd((id)object,bytes,kind);
}
static TestResource *newTestBuffer(NSUInteger n,enum FMBufferOrigin kind) NS_RETURNS_RETAINED;
static TestResource *newTestBuffer(NSUInteger n,enum FMBufferOrigin kind) {
    TestResource *fake=[TestResource new];
    fake.allocatedSize=n+4096;
    track(fake,n,kind);
    return fake;
}
static void testLive(void) {
    const NSUInteger unit=FMBufferThreshold;
    FMBufferSnapshot snapshot;
    assert(!fmSnapshotBuffers(&snapshot));
    track(nil,unit,FMBufferBytes);
    __weak TestResource *observer;
    @autoreleasepool {
        TestResource *tiny=newTestBuffer(unit-1,FMBufferLength);
        assert(!objc_getAssociatedObject(tiny,&fmBufferKey));
        assert(!fmSnapshotBuffers(&snapshot));
        TestResource *length=newTestBuffer(unit,FMBufferLength);
        TestResource *bytes=newTestBuffer(3*unit,FMBufferBytes);
        observer=bytes;
        TestResource *wrapped=[TestResource new];
        fmBufferBegin(2*unit);
        track(wrapped,2*unit,FMBufferLength);
        assert(!objc_getAssociatedObject(wrapped,&fmBufferKey));
        fmBufferEnd((id)wrapped,2*unit,FMBufferNoCopy);
        track(length,unit,FMBufferBytes);
        assert(fmSnapshotBuffers(&snapshot));
        assert(snapshot.all.allocations==3 && snapshot.all.live==3);
        assert(snapshot.all.requested==6*unit && snapshot.all.peak==6*unit);
        assert(snapshot.all.largest==3*unit && snapshot.all.backing==4*unit+8192);
        assert(snapshot.kind[FMBufferNoCopy].backing==0 && snapshot.kind[FMBufferNoCopy].live==1);
        assert(snapshot.kind[FMBufferBytes].largest==3*unit && snapshot.kind[FMBufferLength].live==1);
        assert(!fmSnapshotBuffers(&snapshot));
        bytes=nil;
        assert(!observer);
        assert(fmSnapshotBuffers(&snapshot));
        assert(snapshot.all.live==2 && snapshot.all.peak==6*unit && snapshot.all.requested==3*unit);
        assert(snapshot.kind[FMBufferBytes].backing==0 && snapshot.kind[FMBufferBytes].live==0);
        assert(length && wrapped);
        length=nil; wrapped=nil; tiny=nil;
    }
    assert(fmSnapshotBuffers(&snapshot) && !snapshot.all.live && !snapshot.all.requested && !snapshot.all.backing);
    assert(snapshot.all.allocations==3 && snapshot.all.peak==6*unit && atomic_load(&frees)==4);
    assert(!fmSnapshotBuffers(&snapshot));
}
static void testThreads(void) {
    dispatch_apply(3000,dispatch_get_global_queue(QOS_CLASS_DEFAULT,0),^(size_t i){
        @autoreleasepool {
            NSUInteger n=(1+i%3)*FMBufferThreshold;
            fmBufferBegin(n);
            TestResource *r=newTestBuffer(n,FMBufferLength);
            fmBufferEnd((id)r,n,(enum FMBufferOrigin)(i%3));
            assert(!fmBufferDepth && objc_getAssociatedObject(r,&fmBufferKey));
        }
    });
    FMBufferSnapshot s;
    assert(fmSnapshotBuffers(&s) && s.all.allocations==3003 && !s.all.live);
    assert(!s.all.backing && !s.all.requested && s.all.peak>=6*FMBufferThreshold);
    assert(atomic_load(&frees)==3004);
    for (unsigned i=0;i<3;i++) {
        assert(s.kind[i].allocations==1001 && !s.kind[i].live && !s.kind[i].backing);
    }
}
int main(void) {
    @autoreleasepool {
        testLive();
        testThreads();
        TestResource *r=newTestBuffer(9*FMBufferThreshold,FMBufferNoCopy);
        FMReportBufferAllocations(); FMReportBufferAllocations();
        assert(r); r=nil;
        FMReportBufferAllocations(); FMReportBufferAllocations();
        puts("Buffer lifetime, ownership, accounting, concurrency and deduplication passed.");
    }
}
