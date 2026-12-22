#import "../shim/overrides/AppKit_Bitmap.m"
#import "../shim/overrides/CoreVideo.m"
#include <assert.h>

static int32_t tick(void *clock, const CVTimeStamp *now, const CVTimeStamp *output,
                    CVOptionFlags in, CVOptionFlags *out, void *context) {
    assert(clock && now->videoTimeScale == 60 && now->videoRefreshPeriod == 1);
    assert(output->hostTime > now->hostTime && output->videoTime == now->videoTime + 1);
    dispatch_semaphore_signal((__bridge dispatch_semaphore_t)context);
    return 0;
}
int main(void) {
    @autoreleasepool {
        NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc]
            initWithBitmapDataPlanes:NULL pixelsWide:33 pixelsHigh:32 bitsPerSample:8
            samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:@"RGB"
            bitmapFormat:0 bytesPerRow:0 bitsPerPixel:0];
        assert(bitmap.bitmapData && bitmap.bytesPerRow == 132 && bitmap.bitsPerPixel == 32);
        memset(bitmap.bitmapData, 0xA5, 32 * 132);
        assert(bitmap.bitmapData[32 * 132 - 1] == 0xA5);
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        void *clock = NULL;
        assert(!CVDisplayLinkCreateWithActiveCGDisplays(&clock) && clock);
        assert(!CVDisplayLinkSetOutputCallback(clock, tick, (__bridge void *)sem));
        for (int i=0; i<2; ++i) {
            assert(CVDisplayLinkStart(clock) == 0);
            for (int j=0; j<3; ++j)
                assert(!dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)));
            assert(CVDisplayLinkStop(clock) == 0);
        }
        CVDisplayLinkRelease(clock);
        puts("Cursor bitmap and frame callback checks passed.");
    }
}
