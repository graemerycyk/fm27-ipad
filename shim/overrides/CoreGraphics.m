// CoreGraphics display APIs (macOS-only): one display, the iPad screen, one mode.
#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#import <stdio.h>
#undef NSLog
#define NSLog(...) do { fprintf(stderr, "%s\n", [NSString stringWithFormat:__VA_ARGS__].UTF8String); fflush(stderr); } while (0)


typedef uint32_t CGDirectDisplayID;
typedef struct ShimDisplayMode *CGDisplayModeRef;
struct ShimDisplayMode { int unused; };
static struct ShimDisplayMode gMode;
enum { kShimDisplay = 1 };

// Measured once on the main thread at load (game threads must not touch UIKit).
static CGSize gPixels = {1194, 834};
static double gHz = 120;
__attribute__((constructor)) static void MeasureScreen(void) {
    CGSize s = UIScreen.mainScreen.bounds.size;
    if (s.width > 0) gPixels = s.width >= s.height ? s : CGSizeMake(s.height, s.width);  // games run landscape
    if (UIScreen.mainScreen.maximumFramesPerSecond > 0) gHz = UIScreen.mainScreen.maximumFramesPerSecond;
}
static CGSize ScreenPixels(void) { return gPixels; }

#define EXPORT __attribute__((visibility("default")))

EXPORT int32_t CGGetActiveDisplayList(uint32_t max, CGDirectDisplayID *displays, uint32_t *count) {
    if (displays && max) displays[0] = kShimDisplay;
    if (count) *count = 1;
    return 0;
}
EXPORT int32_t CGGetOnlineDisplayList(uint32_t max, CGDirectDisplayID *displays, uint32_t *count) {
    return CGGetActiveDisplayList(max, displays, count);
}
EXPORT CGDirectDisplayID CGMainDisplayID(void) { return kShimDisplay; }
EXPORT CGDisplayModeRef CGDisplayCopyDisplayMode(CGDirectDisplayID d) { return &gMode; }
EXPORT CFArrayRef CGDisplayCopyAllDisplayModes(CGDirectDisplayID d, CFDictionaryRef options) {
    const void *modes[] = { &gMode };
    return CFArrayCreate(NULL, modes, 1, NULL);  // non-CF elements: no retain/release callbacks
}
EXPORT void CGDisplayModeRelease(CGDisplayModeRef m) {}
EXPORT CGDisplayModeRef CGDisplayModeRetain(CGDisplayModeRef m) { return m; }
EXPORT CFStringRef CGDisplayModeCopyPixelEncoding(CGDisplayModeRef m) {
    // IO32BitDirectPixels, the desktop encoding that matches the BGRA surface.
    return m ? (CFStringRef)CFRetain(CFSTR("--------RRRRRRRRGGGGGGGGBBBBBBBB")) : NULL;
}
EXPORT size_t CGDisplayModeGetWidth(CGDisplayModeRef m) { return ScreenPixels().width; }   // points
EXPORT size_t CGDisplayModeGetHeight(CGDisplayModeRef m) { return ScreenPixels().height; }
EXPORT size_t CGDisplayModeGetPixelWidth(CGDisplayModeRef m) { return ScreenPixels().width; }
EXPORT size_t CGDisplayModeGetPixelHeight(CGDisplayModeRef m) { return ScreenPixels().height; }
EXPORT double CGDisplayModeGetRefreshRate(CGDisplayModeRef m) { return gHz; }
EXPORT CGRect CGDisplayBounds(CGDirectDisplayID d) { CGSize p = ScreenPixels(); return CGRectMake(0, 0, p.width, p.height); }
EXPORT size_t CGDisplayPixelsWide(CGDirectDisplayID d) { return ScreenPixels().width; }
EXPORT size_t CGDisplayPixelsHigh(CGDirectDisplayID d) { return ScreenPixels().height; }
EXPORT int32_t CGWarpMouseCursorPosition(CGPoint p) { return 0; }
EXPORT int32_t CGAssociateMouseAndMouseCursorPosition(int connected) { return 0; }
EXPORT int CGDisplayIsBuiltin(CGDirectDisplayID d) { return 1; }
EXPORT int CGDisplayIsInMirrorSet(CGDirectDisplayID d) { return 0; }
EXPORT int CGDisplayModeIsUsableForDesktopGUI(CGDisplayModeRef m) { return 1; }
EXPORT uint32_t CGDisplayModeGetIOFlags(CGDisplayModeRef m) { return 0x3; }  // valid + safe
EXPORT uint32_t CGDisplayVendorNumber(CGDirectDisplayID d) { return 0x610; }  // Apple
EXPORT uint32_t CGDisplayModelNumber(CGDirectDisplayID d) { return 1; }
EXPORT uint32_t CGDisplaySerialNumber(CGDirectDisplayID d) { return 1; }
EXPORT CGSize CGDisplayScreenSize(CGDirectDisplayID d) {  // millimetres; iPad Pro/Air panels are 264 ppi
    CGSize p = ScreenPixels(); return CGSizeMake(p.width / 132.0 * 25.4, p.height / 132.0 * 25.4);
}
EXPORT id<MTLDevice> CGDirectDisplayCopyCurrentMetalDevice(CGDirectDisplayID d) NS_RETURNS_RETAINED {
    return MTLCreateSystemDefaultDevice();
}

// AppKit provides the corresponding mouse and wheel values for the active event.
@interface NSObject (ShimInputFields)
+ (int64_t)fieldOfEvent:(const void *)token key:(int32_t)field;
+ (NSUInteger)pressedMouseButtons;
+ (NSUInteger)modifierFlags;
@end
EXPORT bool CGEventSourceButtonState(int32_t state, uint32_t button) {
    return button < 64 && ([NSClassFromString(@"NSEvent") pressedMouseButtons] & (1UL << button)) != 0;
}
EXPORT uint64_t CGEventSourceFlagsState(int32_t state) {
    return [NSClassFromString(@"NSEvent") modifierFlags];
}
EXPORT void CGGetLastMouseDelta(int32_t *dx, int32_t *dy) {
    // Touch uses absolute coordinates. There is no captured relative mouse.
    if (dx) *dx = 0;
    if (dy) *dy = 0;
}
EXPORT int64_t CGEventGetIntegerValueField(const void *event,int32_t field) {
    return event ? [NSClassFromString(@"NSEvent") fieldOfEvent:event key:field] : 0;
}
