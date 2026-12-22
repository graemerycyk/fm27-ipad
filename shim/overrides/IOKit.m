// Unity requests a macOS sleep-notification source unconditionally. iPadOS
// manages suspension through UIKit and can return no power notification port.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <stdio.h>

static void idleSource(void *info) {}

__attribute__((visibility("default")))
CFRunLoopSourceRef IONotificationPortGetRunLoopSource(void *port) {
    if (port) {
        typedef CFRunLoopSourceRef (*Lookup)(void *);
        static Lookup original;
        static dispatch_once_t lookup;
        dispatch_once(&lookup, ^{
            void *lib = dlopen("/System/Library/Frameworks/IOKit.framework/Versions/A/IOKit", RTLD_LAZY);
            if (lib) original = (Lookup)dlsym(lib, "IONotificationPortGetRunLoopSource");
        });
        if (original && original != IONotificationPortGetRunLoopSource) return original(port);
    }
    // The caller uses Get ownership. Retain the source for the app's lifetime.
    static CFRunLoopSourceRef source;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFRunLoopSourceContext context = {0};
        context.perform = idleSource;
        source = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context);
        fprintf(stderr, "SHIM no macOS power notification port, using UIKit lifecycle\n");
    });
    return source;
}
