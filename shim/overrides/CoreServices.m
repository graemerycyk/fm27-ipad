#import <Foundation/Foundation.h>
#if !TARGET_OS_OSX
typedef struct UCKeyboardLayout UCKeyboardLayout;
#endif

// The layout data is supplied by our Carbon TIS compatibility functions.
__attribute__((visibility("default")))
int32_t UCKeyTranslate(const UCKeyboardLayout *data, uint16_t code, uint16_t action,
                       uint32_t mods, uint32_t type, uint32_t options, uint32_t *dead,
                       unsigned long capacity, unsigned long *length, UniChar *out) {
    const unsigned char *layout = (const unsigned char *)data;
    if (dead) *dead = 0;
    if (!length) return -50;
    *length = 0;
    if (!layout || !capacity || !out || code >= 128) return -50;
    bool uppercase = (mods & 2) != 0;
    if ((mods & 4) && layout[code] >= 'a' && layout[code] <= 'z') uppercase = !uppercase;
    unsigned char c = layout[code + (uppercase ? 128 : 0)];
    if (c) { *out = c; *length = 1; }
    return 0;
}
