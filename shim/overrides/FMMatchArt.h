#ifndef FM_MATCH_ART_H
#define FM_MATCH_ART_H
#include <fcntl.h>
#include <limits.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

static inline int FMArtReadFlags(int flags) {
    int others = O_ACCMODE | O_CREAT | O_APPEND | O_TRUNC | O_EXCL;
#ifdef O_EVTONLY
    others |= O_EVTONLY | O_SYMLINK;
#endif
    return (flags & others) == O_RDONLY;
}
static inline int FMArtReadMode(const char *mode) {
    return mode && (!strcmp(mode, "r") || !strcmp(mode, "rb") ||
                    !strcmp(mode, "re") || !strcmp(mode, "rbe"));
}
static inline int FMArtReadAccess(int mode) { return mode == F_OK || mode == R_OK; }

// iOS presents the same container as both /private/var/... and /var/....
static inline const char *FMArtRoot(const char *s) {
    return !strncmp(s, "/private/var/", 13) ? s + 8 : s;
}
static inline const char *FMArtRelative(const char *path, const char *root, const char *subdir, int virtualPath) {
    if (!root || *root != '/') return NULL;
    root = FMArtRoot(root);
    size_t n = strlen(root);
    if (n && root[n-1] == '/') --n;
    if (!n || strncmp(path, root, n)) return NULL;
    size_t len = strlen(subdir);
    if (virtualPath ? strncasecmp(path+n, subdir, len) : strncmp(path+n, subdir, len)) return NULL;
    return path + n + len;
}
static inline const char *FMArtLeaf(const char *path, const char *home, const char *app) {
    if (!path || *path != '/' || strstr(path, "/../") || strstr(path, "/./")) return NULL;
    path = FMArtRoot(path);
    const char *leaf = FMArtRelative(path, home, "/Documents/FM27Assets/StreamingAssets/aa/", 0);
    int virtualPath = !leaf;
    if (virtualPath && strstr(path, "/FM27.app/"))
        leaf = FMArtRelative(path, app, "/Mac/Contents/Resources/Data/StreamingAssets/aa/", 1);
    if (!leaf) return NULL;
    if (!strcmp(leaf, "catalog.bin")) return leaf;
    const char segment[] = "StandaloneOSX/";
    const size_t n = sizeof segment - 1;
    if (virtualPath ? strncasecmp(leaf, segment, n) : strncmp(leaf, segment, n)) return NULL;
    leaf += n;
    static const char rooms[]="scenes_scenes_changingroom";
    if (strncmp(leaf, "art-", 4) && strncmp(leaf, "match-", 6) &&
        strncmp(leaf,rooms,sizeof(rooms)-1) &&
        strcmp(leaf,"ui-backgrounds_assets_.bundle") &&
        strcmp(leaf,"ui-backgrounds_assets_common.bundle") &&
        strcmp(leaf,"scenes_scenes_matchplayback.bundle") &&
        strcmp(leaf,"graphics_assets_all.bundle") &&
        strcmp(leaf,"shaders_assets_fm_environment_blendableskybox.bundle")) return NULL;
    const size_t len = strlen(leaf);
    if (len > NAME_MAX - 4 || len <= 7 || strcmp(leaf + len - 7, ".bundle") ||
        strstr(leaf, "..") || strspn(leaf, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.") != len)
        return NULL;
    return leaf;
}

typedef int (*FMArtStat)(const char *, struct stat *);
// Check both components under the signed bundle. The application directory
// comes from dyld, never from the caller's path.
static inline int FMArtRegular(const char *folder, const char *file, FMArtStat inspect, FMArtStat status) {
    struct stat dir, entry, target;
    return inspect && status && inspect(folder, &dir) == 0 && S_ISDIR(dir.st_mode) &&
           inspect(file, &entry) == 0 && S_ISREG(entry.st_mode) &&
           status(file, &target) == 0 && S_ISREG(target.st_mode) &&
           target.st_dev == entry.st_dev && target.st_ino == entry.st_ino;
}
#endif
