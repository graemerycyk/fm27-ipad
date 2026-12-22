// The compatibility builder re-exports CoreFoundation. Observe just the four
// volume questions and leave the actual property, error and ownership intact.
#import <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <dispatch/dispatch.h>
#include <limits.h>
#include "FMPathDiagnostic.h"
#include "FMVolumePath.h"

__attribute__((visibility("default")))
Boolean CFURLCopyResourcePropertyForKey(CFURLRef url, CFStringRef key,
                                        void *value, CFErrorRef *error) {
    static __typeof__(&CFURLCopyResourcePropertyForKey) original;
    static dispatch_once_t once;
    int saved = errno;
    dispatch_once(&once, ^{
        void *framework = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation",
                                 RTLD_LAZY | RTLD_LOCAL | RTLD_FIRST);
        if (framework)
            original = dlsym(framework, "CFURLCopyResourcePropertyForKey");
        if (!original || original == CFURLCopyResourcePropertyForKey)
            original = dlsym(RTLD_NEXT, "CFURLCopyResourcePropertyForKey");
    });
    errno = saved;
    if (!original || original == CFURLCopyResourcePropertyForKey) {
        fputs("FM27-PATH volume provider unavailable\n", stderr);
        errno = saved;
        return false;
    }
    enum FMProbe op = FMProbes;
    if (key == kCFURLVolumeAvailableCapacityKey) op = FMAvailable;
    else if (key == kCFURLVolumeTotalCapacityKey) op = FMTotal;
    else if (key == kCFURLVolumeIsEncryptedKey) op = FMEncrypted;
    else if (key == kCFURLVolumeIsRemovableKey) op = FMRemovable;
    CFURLRef mapped = NULL;
    enum FMPathKind kind = FMOther;
    if (op != FMProbes && url && CFURLIsFileReferenceURL(url)==false) {
        UInt8 path[PATH_MAX];
        if (CFURLGetFileSystemRepresentation(url,true,path,sizeof path)) {
            const char *requested = (const char *)path;
            const char *actual = FMVolumePath(requested);
            if (actual != requested)
                mapped = CFURLCreateFromFileSystemRepresentation(kCFAllocatorDefault,
                            (const UInt8 *)actual,(CFIndex)strlen(actual),false);
            kind = FMPathKindOf(mapped ? actual : requested);
        }
    }
    errno = saved;
    Boolean ok = original(mapped ? mapped : url, key, value, error);
    saved = errno;
    if (mapped) CFRelease(mapped);
    if (op != FMProbes) FMTracePath(op, kind, ok, 0);
    errno = saved;
    return ok;
}
