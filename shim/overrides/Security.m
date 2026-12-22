#import <Security/Security.h>

// The desktop trust-settings database is unavailable on iPadOS. Do not
// report success with a NULL array. All iOS trust evaluation stays in Security.
__attribute__((visibility("default")))
OSStatus SecTrustSettingsCopyCertificates(uint32_t domain, CFArrayRef *certificates) {
    if (certificates) *certificates = NULL;
    return errSecUnimplemented;
}
