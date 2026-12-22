#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <stdatomic.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <stdio.h>
#undef NSLog
#define NSLog(...) do { fprintf(stderr, "%s\n", [NSString stringWithFormat:__VA_ARGS__].UTF8String); fflush(stderr); } while (0)

static NSString *gMacRoot;
static IMP gBundlePath, gExecutablePath, gResourcePath;

static NSString *ShimResourcePath(NSBundle *self, SEL _cmd) {
    return self == NSBundle.mainBundle && gMacRoot ? [gMacRoot stringByAppendingPathComponent:@"Contents/Resources"]
                                                   : ((NSString *(*)(id, SEL))gResourcePath)(self, _cmd);
}

static NSString *ShimBundlePath(NSBundle *self, SEL _cmd) {
    return self == NSBundle.mainBundle && gMacRoot ? gMacRoot : ((NSString *(*)(id, SEL))gBundlePath)(self, _cmd);
}

static NSString *ShimExecutablePath(NSBundle *self, SEL _cmd) {
    NSString *real = ((NSString *(*)(id, SEL))gExecutablePath)(self, _cmd);
    if (self != NSBundle.mainBundle || !gMacRoot) return real;
    return [gMacRoot stringByAppendingFormat:@"/Contents/MacOS/%@", real.lastPathComponent];
}

// URL variants report the same Mac paths (No Man's Sky: resourceURL.path + "/GAMEDATA").
static IMP gBundleURL, gExecutableURL, gResourceURL;
static NSURL *ShimBundleURL(NSBundle *self, SEL _cmd) {
    return self == NSBundle.mainBundle && gMacRoot ? [NSURL fileURLWithPath:ShimBundlePath(self, @selector(bundlePath)) isDirectory:YES]
                                                   : ((NSURL *(*)(id, SEL))gBundleURL)(self, _cmd);
}
static NSURL *ShimResourceURL(NSBundle *self, SEL _cmd) {
    return self == NSBundle.mainBundle && gMacRoot ? [NSURL fileURLWithPath:ShimResourcePath(self, @selector(resourcePath)) isDirectory:YES]
                                                   : ((NSURL *(*)(id, SEL))gResourceURL)(self, _cmd);
}
static NSURL *ShimExecutableURL(NSBundle *self, SEL _cmd) {
    return self == NSBundle.mainBundle && gMacRoot ? [NSURL fileURLWithPath:ShimExecutablePath(self, @selector(executablePath))]
                                                   : ((NSURL *(*)(id, SEL))gExecutableURL)(self, _cmd);
}

// Main-bundle resource lookups fall back to the Mac tree's Contents/Resources.
static IMP gPathForResource, gURLForResource;
static NSString *ShimMacResource(NSString *name, NSString *ext) {
    NSString *file = ext.length ? [name stringByAppendingPathExtension:ext] : name;
    NSString *p = [gMacRoot stringByAppendingFormat:@"/Contents/Resources/%@", file];
    return [NSFileManager.defaultManager fileExistsAtPath:p] ? p : nil;
}
static NSString *ShimPathForResource(NSBundle *self, SEL _cmd, NSString *name, NSString *ext) {
    NSString *r = ((NSString *(*)(id, SEL, id, id))gPathForResource)(self, _cmd, name, ext);
    if (r || self != NSBundle.mainBundle || !name) return r;
    return ShimMacResource(name, ext);
}
static NSURL *ShimURLForResource(NSBundle *self, SEL _cmd, NSString *name, NSString *ext) {
    NSURL *r = ((NSURL *(*)(id, SEL, id, id))gURLForResource)(self, _cmd, name, ext);
    if (r || self != NSBundle.mainBundle || !name) return r;
    NSString *p = ShimMacResource(name, ext);
    return p ? [NSURL fileURLWithPath:p] : nil;
}

__attribute__((constructor)) static void ShimRuntimeInit(void) {
    NSBundle *main = NSBundle.mainBundle;
    NSString *root = main.infoDictionary[@"SHIMMacRoot"];
    if (root) {
        Method bp = class_getInstanceMethod(NSBundle.class, @selector(bundlePath));
        Method ep = class_getInstanceMethod(NSBundle.class, @selector(executablePath));
        gMacRoot = [main.bundlePath stringByAppendingPathComponent:root];
        gBundlePath = method_setImplementation(bp, (IMP)ShimBundlePath);
        gExecutablePath = method_setImplementation(ep, (IMP)ShimExecutablePath);
        gResourcePath = method_setImplementation(class_getInstanceMethod(NSBundle.class, @selector(resourcePath)), (IMP)ShimResourcePath);
        gBundleURL = method_setImplementation(class_getInstanceMethod(NSBundle.class, @selector(bundleURL)), (IMP)ShimBundleURL);
        gResourceURL = method_setImplementation(class_getInstanceMethod(NSBundle.class, @selector(resourceURL)), (IMP)ShimResourceURL);
        gExecutableURL = method_setImplementation(class_getInstanceMethod(NSBundle.class, @selector(executableURL)), (IMP)ShimExecutableURL);
        gPathForResource = method_setImplementation(class_getInstanceMethod(NSBundle.class, @selector(pathForResource:ofType:)), (IMP)ShimPathForResource);
        gURLForResource = method_setImplementation(class_getInstanceMethod(NSBundle.class, @selector(URLForResource:withExtension:)), (IMP)ShimURLForResource);
    }
}

// MARK: Reject requests using this Foundation URL protocol. Other network paths can remain active.

@interface ShimBlockProtocol : NSURLProtocol
@end
@implementation ShimBlockProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)r { return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)r { return r; }
- (void)startLoading {
    [self.client URLProtocol:self didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNotConnectedToInternet userInfo:nil]];
}
- (void)stopLoading {}
@end

static IMP gProtocolClasses;
static NSArray *ShimProtocolClasses(NSURLSessionConfiguration *self, SEL _cmd) {
    NSArray *real = ((NSArray *(*)(id, SEL))gProtocolClasses)(self, _cmd);
    return [@[ShimBlockProtocol.class] arrayByAddingObjectsFromArray:real ?: @[]];
}

__attribute__((constructor)) static void ShimNetworkInit(void) {
    if (![NSBundle.mainBundle.infoDictionary[@"SHIMBlockNetwork"] boolValue]) return;
    [NSURLProtocol registerClass:ShimBlockProtocol.class];
    Method m = class_getInstanceMethod(NSURLSessionConfiguration.class, @selector(protocolClasses));
    gProtocolClasses = method_setImplementation(m, (IMP)ShimProtocolClasses);
    NSLog(@"SHIM URL protocol registered");
}

// MARK: run-loop modes. On macOS, AppKit's modes (NSEventTrackingRunLoopMode, NSModalPanelRunLoopMode)
// are common modes, so input sources keep firing while a game pumps in them. On iOS they are
// unknown custom modes and UIKit/GameController input never arrives. Any non-default mode a game
// runs gets added to the common modes (logged once per mode).
static IMP gRunModeIMP;
static BOOL ShimRunMode(NSRunLoop *self, SEL _cmd, NSRunLoopMode mode, NSDate *limit) {
    static NSMutableSet *seen;
    if (mode && ![mode isEqualToString:NSDefaultRunLoopMode] && ![mode isEqualToString:NSRunLoopCommonModes]) {
        @synchronized (NSRunLoop.class) {
            if (!seen) seen = [NSMutableSet new];
            if (![seen containsObject:mode]) {
                [seen addObject:mode];
                CFRunLoopAddCommonMode(self.getCFRunLoop, (__bridge CFStringRef)mode);
                NSLog(@"SHIM run loop mode %@ added to common modes", mode);
            }
        }
    }
    return ((BOOL (*)(id, SEL, id, id))gRunModeIMP)(self, _cmd, mode, limit);
}

__attribute__((constructor)) static void ShimRunLoopModesInit(void) {
    for (NSString *m in @[@"NSEventTrackingRunLoopMode", @"NSModalPanelRunLoopMode"])
        CFRunLoopAddCommonMode(CFRunLoopGetMain(), (__bridge CFStringRef)m);
    gRunModeIMP = method_setImplementation(class_getInstanceMethod(NSRunLoop.class, @selector(runMode:beforeDate:)), (IMP)ShimRunMode);
}


// Apple's Metal headers mark the old combined depth/stencil format unsupported
// on Apple silicon. macOS exposes a NO capability result. iPadOS lacks the getter.
static BOOL Depth24Supported(id device, SEL sel) {
    extern void vectorStatus(void);
    vectorStatus();
    NSLog(@"SHIM Metal Depth24Unorm_Stencil8 unsupported");
    return NO;
}
// Unity asks Metal's desktop GPU selection questions even on a single
// integrated GPU. These properties have no iPadOS getters.
static BOOL IntegratedGPU(id device, SEL selector) { return YES; }
static BOOL NoExternalGPUFeature(id device, SEL selector) { return NO; }
static NSUInteger BuiltInLocation(id device, SEL selector) { return 0; }
// Presentation timing belongs to iPadOS. CPU writes to shared buffers are
// already visible to the GPU without a managed-storage flush.
static void KeepSystemSync(id layer, SEL selector, BOOL enabled) {}
static void SharedRangeWritten(id buffer, SEL selector, NSRange range) {}
__attribute__((constructor)) static void ConfigureMobileMetal(void) {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        SEL query = NSSelectorFromString(@"isDepth24Stencil8PixelFormatSupported");
        if (device && ![device respondsToSelector:query])
            class_addMethod(object_getClass(device), query, (IMP)Depth24Supported, "B@:");
        Class gpu = object_getClass(device);
        if (gpu) {
            SEL sync = NSSelectorFromString(@"setDisplaySyncEnabled:");
            if (![CAMetalLayer instancesRespondToSelector:sync])
                class_addMethod(CAMetalLayer.class, sync, (IMP)KeepSystemSync, "v@:B");
            id<MTLBuffer> shared = [device newBufferWithLength:256 options:MTLResourceStorageModeShared];
            SEL written = NSSelectorFromString(@"didModifyRange:");
            if (shared && ![shared respondsToSelector:written])
                class_addMethod(object_getClass(shared), written, (IMP)SharedRangeWritten, "v@:{_NSRange=QQ}");
            for (NSString *name in @[@"isLowPower", @"isRemovable", @"isHeadless", @"location"]) {
                SEL sel = NSSelectorFromString(name);
                if ([device respondsToSelector:sel]) continue;
                if ([name isEqualToString:@"location"])
                    class_addMethod(gpu, sel, (IMP)BuiltInLocation, "Q@:");
                else
                    class_addMethod(gpu, sel, [name isEqualToString:@"isLowPower"] ?
                                    (IMP)IntegratedGPU : (IMP)NoExternalGPUFeature, "B@:");
            }
        }
        NSLog(@"SHIM Metal %@", device.name);
    }
}

// MTLStorageModeManaged (macOS-only, value 1) is invalid on iOS; on Apple silicon it behaves
// like Shared, so convert it wherever resources are described.
static const NSUInteger kManagedOption = 1 << MTLResourceStorageModeShift;  // MTLResourceStorageModeManaged
static NSUInteger ShimFixOptions(NSUInteger options, const char *where) {
    if ((options & MTLResourceStorageModeMask) != kManagedOption) return options;
    static atomic_int n;
    if (atomic_fetch_add(&n, 1) == 0) NSLog(@"SHIM Metal managed storage -> shared (first at %s)", where);
    return (options & ~MTLResourceStorageModeMask) | MTLResourceStorageModeShared;
}
#include "FMBufferStats.h"
static IMP gBufLen, gBufBytes, gBufNoCopy, gTexSetMode, gTexSetOpts, gHeapSetMode, gHeapSetOpts;
static __attribute__((ns_returns_retained)) id ShimBufLen(id self, SEL _cmd, NSUInteger len, NSUInteger opts) {
    fmBufferBegin(len);
    id result = ((id __attribute__((ns_returns_retained)) (*)(id, SEL, NSUInteger, NSUInteger))gBufLen)(self, _cmd, len, ShimFixOptions(opts, "newBufferWithLength"));
    fmBufferEnd(result,len,FMBufferLength);
    return result;
}
static __attribute__((ns_returns_retained)) id ShimBufBytes(id self, SEL _cmd, const void *p, NSUInteger len, NSUInteger opts) {
    fmBufferBegin(len);
    id result = ((id __attribute__((ns_returns_retained)) (*)(id, SEL, const void *, NSUInteger, NSUInteger))gBufBytes)(self, _cmd, p, len, ShimFixOptions(opts, "newBufferWithBytes"));
    fmBufferEnd(result,len,FMBufferBytes);
    return result;
}
static __attribute__((ns_returns_retained)) id ShimBufNoCopy(id self, SEL _cmd, void *p, NSUInteger len, NSUInteger opts, id dealloc) {
    fmBufferBegin(len);
    id result = ((id __attribute__((ns_returns_retained)) (*)(id, SEL, void *, NSUInteger, NSUInteger, id))gBufNoCopy)(self, _cmd, p, len, ShimFixOptions(opts, "newBufferWithBytesNoCopy"), dealloc);
    fmBufferEnd(result,len,FMBufferNoCopy);
    return result;
}
static void ShimTexSetMode(id self, SEL _cmd, NSUInteger mode) {
    if (mode == 1) { ShimFixOptions(kManagedOption, "texture storageMode"); mode = MTLStorageModeShared; }
    ((void (*)(id, SEL, NSUInteger))gTexSetMode)(self, _cmd, mode);
}
static void ShimTexSetOpts(id self, SEL _cmd, NSUInteger opts) {
    ((void (*)(id, SEL, NSUInteger))gTexSetOpts)(self, _cmd, ShimFixOptions(opts, "texture resourceOptions"));
}
static void ShimHeapSetMode(id self, SEL _cmd, NSUInteger mode) {
    if (mode == 1) { ShimFixOptions(kManagedOption, "heap storageMode"); mode = MTLStorageModeShared; }
    ((void (*)(id, SEL, NSUInteger))gHeapSetMode)(self, _cmd, mode);
}
static void ShimHeapSetOpts(id self, SEL _cmd, NSUInteger opts) {
    ((void (*)(id, SEL, NSUInteger))gHeapSetOpts)(self, _cmd, ShimFixOptions(opts, "heap resourceOptions"));
}
static IMP Swap(Class c, SEL s, IMP imp) {
    Method m = class_getInstanceMethod(c, s);
    return m ? method_setImplementation(m, imp) : NULL;
}

__attribute__((constructor)) static void ConfigureMobileStorage(void) {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    Class dc=object_getClass(device);
    gBufLen = Swap(dc, @selector(newBufferWithLength:options:), (IMP)ShimBufLen);
    gBufBytes = Swap(dc, @selector(newBufferWithBytes:length:options:), (IMP)ShimBufBytes);
    gBufNoCopy = Swap(dc, @selector(newBufferWithBytesNoCopy:length:options:deallocator:), (IMP)ShimBufNoCopy);
    gTexSetMode = Swap(object_getClass([MTLTextureDescriptor new]), @selector(setStorageMode:), (IMP)ShimTexSetMode);
    gTexSetOpts = Swap(object_getClass([MTLTextureDescriptor new]), @selector(setResourceOptions:), (IMP)ShimTexSetOpts);
    gHeapSetMode = Swap(object_getClass([MTLHeapDescriptor new]), @selector(setStorageMode:), (IMP)ShimHeapSetMode);
    gHeapSetOpts = Swap(object_getClass([MTLHeapDescriptor new]), @selector(setResourceOptions:), (IMP)ShimHeapSetOpts);
}
