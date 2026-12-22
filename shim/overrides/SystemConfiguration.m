// Unity releases the owned result of the desktop computer-name lookup.
// iPadOS has no corresponding desktop setting. Keep the label nonpersonal.
#include <CoreFoundation/CoreFoundation.h>

__attribute__((visibility("default")))
CFStringRef FMTabletComputerName(const void *store, CFStringEncoding *encoding)
    __asm__("_SCDynamicStoreCopyComputerName") CF_RETURNS_RETAINED;

CFStringRef FMTabletComputerName(const void *store, CFStringEncoding *encoding) {
    (void)store;
    if (encoding) *encoding = kCFStringEncodingUTF8;
    return CFStringCreateWithCString(kCFAllocatorDefault, "iPad", kCFStringEncodingUTF8);
}

#ifdef FM_COMPUTER_NAME_TEST
#include <assert.h>
#include <stdio.h>
int main(void) {
    CFStringEncoding encoding = kCFStringEncodingInvalidId;
    CFStringRef a = FMTabletComputerName(NULL, NULL);
    CFStringRef b = FMTabletComputerName(NULL, &encoding);
    assert(a && b && CFEqual(a, CFSTR("iPad")) && CFEqual(a, b));
    assert(encoding == kCFStringEncodingUTF8);
    CFRelease(a);
    assert(CFStringGetLength(b) == 4);
    CFRelease(b);
    puts("Desktop computer name ownership test passed.");
    return 0;
}
#endif
