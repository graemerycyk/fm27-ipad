#import <Foundation/Foundation.h>

// Carbon event time and UIKit event timestamps both use seconds since startup.
__attribute__((visibility("default"))) double GetCurrentEventTime(void) {
    return NSProcessInfo.processInfo.systemUptime;
}

// Desktop virtual key codes used by Unity's physical-key lookup. UITextField
// remains responsible for the user's actual text and international input.
static NSDictionary *keyboardSource(void) {
    static NSDictionary *source;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Columns 0-15, 16-31, 32-47 and 48-53 respectively.
        static const char normal[] =
          "asdfhgzxcv\0bqwer" "yt123465=97-80]o"
          "u[ip\rlj'k;\\,/nm." "\t \x60\b\0\x1b";
        static const char shifted[] =
          "ASDFHGZXCV\0BQWER" "YT!@#$^%+(&_*)}O"
          "U{IP\rLJ\"K:|<?NM>" "\t ~\b\0\x1b";
        _Static_assert(sizeof(normal) == 55 && sizeof(shifted) == 55, "Key positions must match");
        unsigned char keys[2][128] = {0};
        memcpy(keys[0], normal, sizeof(normal)-1);
        memcpy(keys[1], shifted, sizeof(shifted)-1);
        source = @{@"kTISPropertyInputSourceID": @"com.apple.keylayout.US",
                   @"kTISPropertyInputSourceType": @"kTISTypeKeyboardLayout",
                   @"kTISPropertyUnicodeKeyLayoutData": [NSData dataWithBytes:keys length:sizeof(keys)]};
    });
    return source;
}
#define EXPORT __attribute__((visibility("default")))
EXPORT uint8_t LMGetKbdType(void) { return 40; }
EXPORT CFTypeRef TISCopyCurrentKeyboardInputSource(void) { return CFBridgingRetain(keyboardSource()); }
EXPORT CFTypeRef TISCopyCurrentKeyboardLayoutInputSource(void) { return CFBridgingRetain(keyboardSource()); }
EXPORT CFTypeRef TISCopyCurrentASCIICapableKeyboardLayoutInputSource(void) { return CFBridgingRetain(keyboardSource()); }
EXPORT const void *TISGetInputSourceProperty(CFDictionaryRef source, CFStringRef key) {
    return source && key ? CFDictionaryGetValue(source, key) : NULL;
}
