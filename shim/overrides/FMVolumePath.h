#ifndef FM_VOLUME_PATH_H
#define FM_VOLUME_PATH_H
#include <string.h>
#include <mach-o/dyld.h>

// The logical Mac executable lives below Mac/Contents/MacOS so the player
// finds its resources. The iOS volume belongs to the actual signed image.
// Match only a query for this process's own virtual executable.
static inline const char *FMVolumeNormalize(const char *s) {
    return strncmp(s,"/private/var/",13)==0 ? s+8 : s;
}
static inline const char *FMVolumeForExecutable(const char *requested, const char *image) {
    if (!requested || !image) return requested;
    const char *native = FMVolumeNormalize(image);
    const char *candidate = FMVolumeNormalize(requested);
    const char *leaf = strrchr(native,'/');
    if (!leaf || strcmp(leaf,"/FM27")) return requested;
    const size_t n=(size_t)(leaf-native);
    const char suffix[]="/FM27.app";
    if (n<sizeof(suffix)-1 || memcmp(leaf-(sizeof(suffix)-1),suffix,sizeof(suffix)-1)) return requested;
    if (strncmp(native,candidate,n) || strcmp(candidate+n,"/Mac/Contents/MacOS/FM27")) return requested;
    return image;
}
static inline const char *FMVolumePath(const char *requested) {
    return FMVolumeForExecutable(requested,_dyld_get_image_name(0));
}
#endif
