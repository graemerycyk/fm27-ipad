#import <Foundation/Foundation.h>
#include <assert.h>

extern CFTypeRef TISCopyCurrentASCIICapableKeyboardLayoutInputSource(void);
extern const void *TISGetInputSourceProperty(CFDictionaryRef, CFStringRef);

static UniChar translate(const unsigned char *p, uint16_t code, uint32_t mods) {
    uint32_t dead = 5;
    UniCharCount len = 42;
    UniChar c = 0;
    assert(UCKeyTranslate((const UCKeyboardLayout *)p, code, 0, mods, 40, 0, &dead, 1, &len, &c) == 0);
    assert(dead == 0 && len == (c != 0));
    return c;
}

int main(void) {
    @autoreleasepool {
        CFDictionaryRef source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
        assert(source);
        CFDataRef data = TISGetInputSourceProperty(source, CFSTR("kTISPropertyUnicodeKeyLayoutData"));
        assert(data && CFDataGetLength(data) == 256);
        const unsigned char *keys = CFDataGetBytePtr(data);
        assert(translate(keys, 0, 0) == 'a' && translate(keys, 0, 2) == 'A');
        assert(translate(keys, 0, 4) == 'A' && translate(keys, 0, 6) == 'a');
        assert(translate(keys, 18, 2) == '!' && translate(keys, 25, 0) == '9');
        assert(translate(keys, 28, 2) == '*' && translate(keys, 29, 2) == ')');
        assert(translate(keys, 36, 0) == '\r' && translate(keys, 39, 2) == '"');
        assert(translate(keys, 49, 0) == ' ' && translate(keys, 53, 0) == 27);
        assert(translate(keys, 123, 0) == 0);
        CFRelease(source);
    }
    puts("Unity keyboard layout checks passed.");
    return 0;
}
