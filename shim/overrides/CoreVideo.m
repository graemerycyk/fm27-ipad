// CoreVideo's desktop display link calls the player from a separate thread.
// Avoid the main queue because the Unity player can wait on that callback.
#import <Foundation/Foundation.h>
#import <CoreVideo/CVBase.h>
#import <mach/mach_time.h>
#include <stdio.h>

typedef int32_t (*PlayerCallback)(void *, const CVTimeStamp *, const CVTimeStamp *,
                                  CVOptionFlags, CVOptionFlags *, void *);
enum { frameRate = 60 };
@interface FMFrameClock : NSObject
@property(nonatomic) PlayerCallback callback;
@property(nonatomic) void *context;
@property(nonatomic, strong) dispatch_source_t timer;
@property(nonatomic) uint64_t period;
@property(nonatomic) uint64_t origin;
@end

@implementation FMFrameClock
- (void)tick:(dispatch_source_t)sender {
    PlayerCallback call;
    void *ctx;
    @synchronized (self) {
        if (sender != _timer) return;
        call = _callback;
        ctx = _context;
    }
    if (!call) return;
    uint64_t clock = mach_absolute_time();
    CVTimeStamp now = {0};
    now.hostTime = clock;
    now.videoTimeScale = frameRate;
    now.videoTime = (int64_t)((clock - _origin + _period / 2) / _period);
    now.videoRefreshPeriod = 1;
    now.rateScalar = 1.0;
    now.flags = kCVTimeStampVideoHostTimeValid | kCVTimeStampVideoRefreshPeriodValid |
                kCVTimeStampRateScalarValid;
    CVTimeStamp output = now;
    output.hostTime += _period;
    output.videoTime++;
    CVOptionFlags flags = 0;
    call((__bridge void *)self, &now, &output, 0, &flags, ctx);
    if (now.videoTime == 1 || now.videoTime == 120)
        fprintf(stderr, "SHIM Unity clock callback %lld\n", (long long)now.videoTime);
}
@end

#define EXPORT __attribute__((visibility("default")))
EXPORT int32_t CVDisplayLinkCreateWithActiveCGDisplays(void **out) {
    if (!out) return -6661;
    FMFrameClock *clock = [FMFrameClock new];
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    clock.period = (uint64_t)NSEC_PER_SEC * timebase.denom / timebase.numer / frameRate;
    clock.origin = mach_absolute_time();
    *out = (void *)CFBridgingRetain(clock);
    return 0;
}
EXPORT int32_t CVDisplayLinkCreateWithCGDisplay(uint32_t display, void **out) {
    return CVDisplayLinkCreateWithActiveCGDisplays(out);
}
EXPORT CVTime CVDisplayLinkGetNominalOutputVideoRefreshPeriod(void *link) {
    return (CVTime){1, frameRate, 0};
}
EXPORT double CVDisplayLinkGetActualOutputVideoRefreshPeriod(void *link) { return 1.0 / frameRate; }
EXPORT int32_t CVDisplayLinkSetCurrentCGDisplay(void *link, uint32_t display) { return link ? 0 : -6661; }
EXPORT int32_t CVDisplayLinkSetOutputCallback(void *link, PlayerCallback callback, void *ctx) {
    FMFrameClock *clock = (__bridge FMFrameClock *)link;
    if (!clock) return -6661;
    @synchronized (clock) { clock.callback = callback; clock.context = ctx; }
    return 0;
}
EXPORT int32_t CVDisplayLinkStart(void *link) {
    FMFrameClock *clock = (__bridge FMFrameClock *)link;
    if (!clock) return -6661;
    @synchronized (clock) {
        if (clock.timer) return 0;
        dispatch_queue_t q = dispatch_queue_create("fm27.frames", dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
        clock.timer = timer;
        __weak FMFrameClock *weakClock = clock;
        __weak dispatch_source_t weakTimer = timer;
        dispatch_source_set_event_handler(timer, ^{
            @autoreleasepool { [weakClock tick:weakTimer]; }
        });
        uint64_t interval = NSEC_PER_SEC / frameRate;
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, interval), interval, 300000);
        dispatch_resume(timer);
    }
    return 0;
}
EXPORT int32_t CVDisplayLinkStop(void *link) {
    FMFrameClock *clock = (__bridge FMFrameClock *)link;
    if (!clock) return -6661;
    @synchronized (clock) {
        if (clock.timer) dispatch_source_cancel(clock.timer);
        clock.timer = nil;
    }
    return 0;
}
EXPORT void CVDisplayLinkRelease(void *link) {
    if (!link) return;
    CVDisplayLinkStop(link);
    CFRelease(link);
}
