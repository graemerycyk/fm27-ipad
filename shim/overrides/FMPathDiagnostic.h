#ifndef FM_PATH_DIAGNOSTIC_H
#define FM_PATH_DIAGNOSTIC_H

#include <errno.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

// Only these fixed labels can reach the trace. Never include caller strings.
enum FMPathKind { FMOther, FMVirtual, FMNative, FMMacFolder, FMAssets, FMApp, FMRoot, FMKinds };
enum FMProbe { FMExe, FMRealpath, FMStat, FMAccess, FMStatFS, FMAvailable, FMTotal,
               FMEncrypted, FMRemovable, FMProbes };

static inline enum FMPathKind FMPathKindOf(const char *path) {
    if (!path) return FMOther;
    if (!strcmp(path, "/")) return FMRoot;
    const char *rel = strstr(path, "/FM27.app/");
    if (!rel) return strstr(path, "/Documents/FM27Assets/") ? FMAssets : FMOther;
    rel += sizeof("/FM27.app/") - 1;
    if (!strcmp(rel, "Mac/Contents/MacOS/FM27")) return FMVirtual;
    if (!strcmp(rel, "FM27")) return FMNative;
    if (!strncmp(rel, "Mac/Contents/MacOS", sizeof("Mac/Contents/MacOS") - 1)) return FMMacFolder;
    if (strstr(rel, "/Resources/")) return FMAssets;
    return FMApp;
}

// Rate-limit separately for successes and failures so a miss cannot be hidden
// by an earlier success. Only POSIX calls have meaningful errno values.
static inline void FMTracePath(enum FMProbe op, enum FMPathKind kind, int ok, int error) {
    static const char *const operations[] = {"executable", "realpath", "stat", "access", "statfs",
                                             "available", "total", "encrypted", "removable"};
    static const char *const kinds[] = {"other", "virtual-exe", "native-exe", "mac-dir",
                                         "assets", "bundle", "root"};
    static atomic_uint hits[FMProbes][FMKinds][2];
    const int saved = errno;
    if (atomic_fetch_add_explicit(&hits[op][kind][!!ok], 1, memory_order_relaxed) < 2)
        fprintf(stderr, "FM27-PATH op=%s kind=%s ok=%d errno=%d\n",
                operations[op], kinds[kind], !!ok, ok ? 0 : error);
    errno = saved;
}
#endif
