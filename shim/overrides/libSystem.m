// libSystem on iOS: path redirects, case-insensitive paths, crash-site logging.
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <dirent.h>
#import <fcntl.h>
#import <stdarg.h>
#import <stdio.h>
#import <sys/stat.h>
#import <signal.h>
#import <objc/runtime.h>
#import <sys/ucontext.h>
#import <unistd.h>
#import <stdio.h>
#import <stdatomic.h>
#include "FMAssetPaths.h"
#include "FMMatchArt.h"
#include "FMPathDiagnostic.h"
#include "FMVolumePath.h"
#include <sys/mount.h>
#undef NSLog
#define NSLog(...) do { fprintf(stderr, "%s\n", [NSString stringWithFormat:__VA_ARGS__].UTF8String); fflush(stderr); } while (0)


// MARK: Path redirects (Info.plist SHIMPathRedirects: {"/Resources/Packages": "Documents/packages"})
// Big game data lives in the app's Documents (copied once for an in-place update) instead of
// the bundle. Any path containing a key (case-insensitive) is rewritten from that point to
// <home>/<value>. Covers the libc file calls Mac games use.

static NSDictionary<NSString *, NSString *> *Redirects(void) {
    static NSDictionary *r;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ r = NSBundle.mainBundle.infoDictionary[@"SHIMPathRedirects"] ?: @{}; });
    return r;
}

static const char *FixCase(const char *path, char *buf, size_t size);

static const char *InApp(const char *target, char *buf, size_t size) {
    const char *exe = _dyld_get_image_name(0);
    const char *slash = exe ? strrchr(exe, '/') : NULL;
    if (!slash) return NULL;
    int n = snprintf(buf, size, "%.*s/%s", (int)(slash - exe), exe, target);
    return n > 0 && (size_t)n < size ? buf : NULL;
}

#define PLUGIN_RESOURCES "Mac/Contents/PlugIns/game_plugin.bundle/Contents/Resources"

// The signed native library no longer sits next to its desktop data.
static void ConfigurePluginResources(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Direct Xcode launches need the signed executable directory as
        // the initial working directory for Valve's development metadata.
        char appRoot[PATH_MAX], metadata[PATH_MAX];
        if (InApp("steam_appid.txt", metadata, sizeof metadata) &&
            access(metadata, R_OK) == 0 && InApp(".", appRoot, sizeof appRoot)) {
            if (chdir(appRoot) != 0 || access("steam_appid.txt", R_OK) != 0)
                fprintf(stderr, "FM27 development directory unavailable\n");
            else
                fprintf(stderr, "FM27 development directory ready\n");
        }
        char resources[PATH_MAX];
        if (!InApp(PLUGIN_RESOURCES, resources, sizeof resources)) return;
        void (*status)(void)=dlsym(RTLD_DEFAULT,"vectorStatus");
        if(status)status();
        NSDictionary *fs=[NSFileManager.defaultManager attributesOfFileSystemForPath:NSHomeDirectory() error:nil];
        fprintf(stderr,"SHIM FM27 storage free MiB %llu\n", [fs[NSFileSystemFreeSize] unsignedLongLongValue] / 1048576ULL);
        NSString *db = Redirects()[@"/game_plugin.bundle/Contents/Resources/shared/data"];
        if (db) {
            NSString *source = [NSHomeDirectory() stringByAppendingPathComponent:db];
            for (NSString *suffix in @[@"sianim/skeletons/config.xml",@"sianim/skeletons/male/skeleton.json",@"sianim/skeletons/female/skeleton.json"]) {
                NSString *file = [source stringByAppendingPathComponent:suffix];
                fprintf(stderr,"SHIM FM27 animation preflight %d\n",[NSFileManager.defaultManager isReadableFileAtPath:file]);
            }
        }
        if (setenv("ICU_DATA", resources, 0) == 0)
            fprintf(stderr, "SHIM configured bundled ICU resources\n");
    });
}

// Unity loads IL2CPP by name at runtime. Its desktop search starts at
// Contents/Frameworks, while signed iPad libraries live in app/Frameworks.
static const char *NativeModule(const char *path, char *buf, size_t size) {
    if (!path) return NULL;
    const char *leaf = strrchr(path, '/');
    leaf = leaf ? leaf + 1 : path;
    const char *target = NULL;
    if (!strcmp(leaf,"GameAssembly.dylib"))
        target = "Frameworks/GameAssembly.dylib";
    else if (!strcmp(leaf,"lib_burst_generated.bundle"))
        target = "Mac/Contents/PlugIns/lib_burst_generated.bundle";
    else if (!strcmp(leaf,"game_plugin") || !strcmp(leaf,"libgame_plugin.dylib") ||
             !strcmp(leaf,"game_plugin.dylib"))
        target = "Frameworks/game_plugin.dylib";
    else if (!strcmp(leaf,"GadsmePlugin") || !strcmp(leaf,"GadsmeMacPlugin"))
        target = "Frameworks/GadsmePlugin.dylib";
    // Leave optional desktop crash reporting to Unity's normal lookup.
    // Test with the native desktop exception monitor absent.
    return target ? InApp(target, buf, size) : NULL;
}

// Called only by the packaged Mac components linked to this compatibility
// library. Keep the platform loader and its standard signature checks.
__attribute__((visibility("default"))) void *dlopen(const char *path, int mode) {
    void *(*systemOpen)(const char *, int) = dlsym(RTLD_NEXT, "dlopen");
    if (!systemOpen || systemOpen == dlopen) return NULL;
    char buf[PATH_MAX];
    const char *mapped = NativeModule(path, buf, sizeof buf);
    if (!mapped) return systemOpen(path, mode);
    const char *leaf = strrchr(mapped, '/') + 1;
    if (!strcmp(leaf, "game_plugin.dylib")) ConfigurePluginResources();
    void *h = systemOpen(mapped, mode);
    if (h) {
        static atomic_bool loggedPlugin;
        if (!strcmp(leaf, "game_plugin.dylib") && !atomic_load(&loggedPlugin)) {
            void (*afterPlugin)(void)=dlsym(RTLD_DEFAULT,"FMVectorAfterPlugin");
            if(afterPlugin)afterPlugin();
        }
        if (strcmp(leaf, "game_plugin.dylib") || !atomic_exchange(&loggedPlugin, true))
            fprintf(stderr,"SHIM loaded %s via signed app path\n",leaf);
    }
    else {
        const char *reason = dlerror();
        fprintf(stderr,"SHIM failed native module load (loader error=%d)\n",reason != NULL);
        // Preserve the platform's error for the calling player.
        return systemOpen(mapped, mode);
    }
    return h;
}

// Returns path itself, or a rewritten copy in buf (redirects, then case-insensitive matching).
static const char *RedirectOnly(const char *path, char *buf, size_t size);
static const char *Redirect(const char *path, char *buf, size_t size) {
    if (!path) return path;
    // Worker threads can perform an entire scene load without draining
    // their outer pool. Keep Foundation path temporaries local to the lookup.
    int saved = errno;
    const char *result;
    @autoreleasepool {
        char tmp[PATH_MAX];
        const char *p = RedirectOnly(path, tmp, sizeof tmp);
        result = FixCase(p, buf, size);
        if (result == tmp) { strlcpy(buf, tmp, size); result = buf; }
    }
    errno = saved;
    return result;
}
// Info.plist SHIMAppParentRedirect = "Documents/<game>": games that keep data next to their .app
// (Cyberpunk: archive/, engine/, r6/) see the iOS install folder there, which is read-only and
// changes per install. Paths in the app's parent folder (other than the app) go to <home>/<value>.
static const char *AppParentRedirect(const char *path, char *buf, size_t size) {
    static char parent[PATH_MAX], privParent[PATH_MAX], app[NAME_MAX + 1];
    static size_t parentLen, privLen;
    static NSString *target;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        target = NSBundle.mainBundle.infoDictionary[@"SHIMAppParentRedirect"];
        char exe[PATH_MAX]; uint32_t n = sizeof exe;
        int (*actualPath)(char *, uint32_t *) = dlsym(dlopen("/usr/lib/libSystem.B.dylib", RTLD_LAZY), "_NSGetExecutablePath");
        if (!target || !actualPath || actualPath(exe, &n)) return;
        NSString *appPath = @(exe).stringByDeletingLastPathComponent;            // .../<UUID>/X.app
        strlcpy(app, appPath.lastPathComponent.fileSystemRepresentation, sizeof app);
        strlcpy(parent, appPath.stringByDeletingLastPathComponent.fileSystemRepresentation, sizeof parent);
        if (!strncmp(parent, "/private/", 9)) strlcpy(privParent, parent + 8, sizeof privParent);
        else snprintf(privParent, sizeof privParent, "/private%s", parent);
        parentLen = strlen(parent); privLen = strlen(privParent);
    });
    if (!target || !parentLen || !path) return path;
    const char *rest = NULL;
    if (!strncmp(path, parent, parentLen) && path[parentLen] == '/') rest = path + parentLen + 1;
    else if (!strncmp(path, privParent, privLen) && path[privLen] == '/') rest = path + privLen + 1;
    if (!rest || (!strncmp(rest, app, strlen(app)) && (rest[strlen(app)] == '/' || !rest[strlen(app)]))) return path;
    snprintf(buf, size, "%s/%s/%s", NSHomeDirectory().fileSystemRepresentation, target.UTF8String, rest);
    return buf;
}

static const char *RedirectOnly(const char *path, char *buf, size_t size) {
    // Diagnose resource roots only. No home paths or filenames from careers.
    if (path && !strcasestr(path,"/Documents/") && !strcasestr(path,"/Library/")) {
        const char *rel=strcasestr(path,"/FM27.app/");
        if (rel && (strcasestr(rel,"/shared") || strcasestr(rel,"/sianim") ||
            strcasestr(rel,"/data/") || strcasestr(rel,"/special folders") ||
            strcasestr(rel,"/skeleton"))) {
            static atomic_uint count;
            if (!strcasestr(rel,"/StreamingAssets") && !strcasestr(rel,"/Resources/Data/") &&
                atomic_fetch_add(&count,1)<18)
                fprintf(stderr,"SHIM FM27 resource probe\n");
        }
    }
    const char *leaf = path ? strrchr(path, '/') : NULL;
    leaf = leaf ? leaf + 1 : path;
    if (leaf && !strcasecmp(leaf, "icudt65l.dat"))
        return InApp(PLUGIN_RESOURCES "/icudt65l.dat", buf, size) ?: path;
    if (leaf && !strcasecmp(leaf, "special folders.xml")) {
        static atomic_bool prior;
        if (!atomic_exchange(&prior,true)) fprintf(stderr, "SHIM FM27 folder configuration requested\n");
        return InApp(PLUGIN_RESOURCES "/special folders.xml", buf, size) ?: path;
    }
    const char *tail = NULL;
    enum AssetRoot root = assetLocation(path, &tail);
    if (root != OutsideAssets) {
        char base[PATH_MAX];
        const char *dir = root == SharedResources ? PLUGIN_RESOURCES "/shared/data" :
                          root == SharedParent ? PLUGIN_RESOURCES "/shared" : PLUGIN_RESOURCES "/data";
        NSString *redirect = root == SharedResources ? Redirects()[@"/game_plugin.bundle/Contents/Resources/shared/data"] : nil;
        if (redirect) {
            int n=snprintf(base, sizeof base, "%s/%s", NSHomeDirectory().fileSystemRepresentation, redirect.UTF8String);
            if (n<0 || (size_t)n>=sizeof base) return path;
        } else if (!InApp(dir, base, sizeof base)) return path;
        const char *group = (assetPrefix(tail,"/skeletons") || assetPrefix(tail,"skeletons")) ? "/sianim/" :
                            (tail[0] && tail[0] != '/') ? "/" : "";
        if (tail[0]=='/' && assetPrefix(tail,"/skeletons")) group="/sianim";
        int n=snprintf(buf,size,"%s%s%s",base,group,tail);
        if (n<0 || (size_t)n>=size) return path;
        static atomic_uint seen;
        unsigned bit = root==SimulationResources ? 1 : (strcasestr(tail,"skeleton") ? 2 : 4);
        if (!(atomic_fetch_or(&seen,bit)&bit)) {
            fprintf(stderr,"SHIM FM27 asset root %s\n",bit==1?"simulation":(bit==2?"skeleton":"shared"));
            if(bit==2) {
                void (*afterPlugin)(void)=dlsym(RTLD_DEFAULT,"FMVectorAfterPlugin");
                if(afterPlugin)afterPlugin();
            }
        }
        return buf;
    }
    const char *module = NativeModule(path, buf, size);
    if (module) return module;
    const char *a = AppParentRedirect(path, buf, size);
    if (a != path) return a;
    if (!path || !Redirects().count) return path;
    for (NSString *key in Redirects()) {
        const char *hit = strcasestr(path, key.UTF8String);
        if (!hit) continue;
        snprintf(buf, size, "%s/%s%s", NSHomeDirectory().fileSystemRepresentation, Redirects()[key].UTF8String, hit + key.length);
        return buf;
    }
    return path;
}

static void *RealLibc(const char *name);

// Mac file systems ignore case and Mac games rely on it (Crimson Desert lowercases its whole
// save path). For paths inside the app container, match each component case-insensitively
// against the disk, like macOS. Only runs when the exact path doesn't exist.
static const char *FixCase(const char *path, char *buf, size_t size) {
    static char home[PATH_MAX], privHome[PATH_MAX];
    static size_t homeLen, privLen;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        strlcpy(home, NSHomeDirectory().fileSystemRepresentation, sizeof home);  // /private/var/mobile/... or /var/...
        if (!strncmp(home, "/private/", 9)) strlcpy(privHome, home + 8, sizeof privHome);       // /var/...
        else snprintf(privHome, sizeof privHome, "/private%s", home);
        homeLen = strlen(home); privLen = strlen(privHome);
    });
    size_t prefix = 0;
    if (!strncasecmp(path, home, homeLen)) prefix = homeLen;
    else if (!strncasecmp(path, privHome, privLen)) prefix = privLen;
    else return path;
    static int (*realAccess)(const char *, int);
    if (!realAccess) realAccess = RealLibc("access");
    if (realAccess(path, F_OK) == 0) return path;
    static DIR *(*realOpendir)(const char *);
    if (!realOpendir) realOpendir = RealLibc("opendir");
    char out[PATH_MAX];
    strlcpy(out, home, sizeof out);
    const char *rest = path + prefix;
    while (*rest == '/') rest++;
    while (*rest) {
        const char *slash = strchr(rest, '/');
        size_t len = slash ? (size_t)(slash - rest) : strlen(rest);
        char comp[NAME_MAX + 1];
        snprintf(comp, sizeof comp, "%.*s", (int)len, rest);
        char probe[PATH_MAX];
        snprintf(probe, sizeof probe, "%s/%s", out, comp);
        if (realAccess(probe, F_OK) != 0) {
            DIR *d = realOpendir(out);
            struct dirent *e;
            while (d && (e = readdir(d))) if (!strcasecmp(e->d_name, comp)) { strlcpy(comp, e->d_name, sizeof comp); break; }
            if (d) closedir(d);
        }
        strlcat(out, "/", sizeof out);
        strlcat(out, comp, sizeof out);
        rest += len;
        while (*rest == '/') rest++;
    }
    strlcpy(buf, out, size);
    return buf;
}

static void *RealLibc(const char *name) {
    static void *h;
    if (!h) h = dlopen("/usr/lib/libSystem.B.dylib", RTLD_LAZY);
    return dlsym(h, name);
}

#define REAL(ret, name, ...) static ret (*real)(__VA_ARGS__); if (!real) real = RealLibc(name)

#define EXPORT __attribute__((visibility("default")))

// Only packaged match artwork and its corresponding catalog are eligible. Validate the
// caller too, since ordinary asset redirects also allow substring matches.
static const char *MatchArt(const char *path, const char *resolved, char *out, const char **name) {
    if (!path || !resolved || (!strstr(resolved, ".bundle") && !strstr(resolved, "/catalog.bin"))) return NULL;
    int saved = errno;
    static char home[PATH_MAX], app[PATH_MAX];
    static FMArtStat inspect, status;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        strlcpy(home, NSHomeDirectory().fileSystemRepresentation, sizeof home);
        InApp("", app, sizeof app);
        inspect = RealLibc("lstat");
        status = RealLibc("stat");
    });
    const char *leaf = FMArtLeaf(resolved, home, app);
    const char *source = leaf ? FMArtLeaf(path, home, app) : NULL;
    const char *result = NULL;
    if (source && !strcmp(source, leaf)) {
        if (name) *name = leaf;
        char target[PATH_MAX], folder[PATH_MAX];
        int n = snprintf(target, sizeof target, "FM27MatchArt/%s.bin", leaf);
        if (n > 0 && (size_t)n < sizeof target && InApp("FM27MatchArt", folder, sizeof folder) &&
            InApp(target, out, PATH_MAX) && FMArtRegular(folder, out, inspect, status))
            result = out;
    }
    errno = saved;
    return result;
}

static void TraceMatchArt(const char *leaf, int packaged) {
    if (!leaf) return;
    int saved = errno;
    static atomic_uint counts[2][2];
    int catalog = !strcmp(leaf, "catalog.bin");
    unsigned count = atomic_fetch_add_explicit(&counts[catalog][!!packaged], 1, memory_order_relaxed) + 1;
    if (catalog) {
        if (count <= 3)
            fprintf(stderr, "FM27 MatchArt catalog %s count=%u\n", packaged ? "loaded" : "fallback", count);
    } else if (!strcmp(leaf, "graphics_assets_all.bundle") || count <= 12 || !(count & (count - 1)))
        fprintf(stderr, "FM27 MatchArt %s count=%u %s\n", packaged ? "low-res" : "fallback", count, leaf);
    errno = saved;
}

EXPORT int open(const char *path, int flags, ...) {
    REAL(int, "open", const char *, int, ...);
    int mode = 0;
    if (flags & O_CREAT) { va_list ap; va_start(ap, flags); mode = va_arg(ap, int); va_end(ap); }
    char buf[PATH_MAX], art[PATH_MAX];
    const char *resolved = Redirect(path, buf, sizeof buf), *leaf = NULL;
    const char *low = FMArtReadFlags(flags) ? MatchArt(path, resolved, art, &leaf) : NULL;
    if (low) {
        int fd = real(low, flags, mode);
        if (fd >= 0) { TraceMatchArt(leaf, 1); return fd; }
    }
    TraceMatchArt(leaf, 0);
    return real(resolved, flags, mode);
}
EXPORT FILE *fopen(const char *path, const char *m) {
    REAL(FILE *, "fopen", const char *, const char *);
    char buf[PATH_MAX], art[PATH_MAX];
    const char *resolved = Redirect(path, buf, sizeof buf), *leaf = NULL;
    const char *low = FMArtReadMode(m) ? MatchArt(path, resolved, art, &leaf) : NULL;
    if (low) {
        FILE *f = real(low, m);
        if (f) { TraceMatchArt(leaf, 1); return f; }
    }
    TraceMatchArt(leaf, 0);
    return real(resolved, m);
}
EXPORT int stat(const char *path, struct stat *st) {
    REAL(int, "stat", const char *, struct stat *);
    char buf[PATH_MAX], art[PATH_MAX];
    const char *resolved = Redirect(path, buf, sizeof buf);
    const char *low = MatchArt(path, resolved, art, NULL);
    int r = low && !real(low, st) ? 0 : real(resolved, st);
    enum FMPathKind kind = FMPathKindOf(path);
    if (kind == FMVirtual || kind == FMNative || kind == FMMacFolder)
        FMTracePath(FMStat, kind, !r, errno);
    return r;
}
EXPORT int access(const char *path, int m) {
    REAL(int, "access", const char *, int);
    char buf[PATH_MAX], art[PATH_MAX];
    const char *resolved = Redirect(path, buf, sizeof buf);
    const char *low = FMArtReadAccess(m) ? MatchArt(path, resolved, art, NULL) : NULL;
    int r = low && !real(low, m) ? 0 : real(resolved, m);
    enum FMPathKind kind = FMPathKindOf(path);
    if (kind == FMVirtual || kind == FMNative || kind == FMMacFolder)
        FMTracePath(FMAccess, kind, !r, errno);
    return r;
}
EXPORT DIR *opendir(const char *path) { REAL(DIR *, "opendir", const char *); char buf[PATH_MAX]; return real(Redirect(path, buf, sizeof buf)); }
EXPORT int mkdir(const char *path, mode_t m) { REAL(int, "mkdir", const char *, mode_t); char buf[PATH_MAX]; return real(Redirect(path, buf, sizeof buf), m); }
EXPORT int rmdir(const char *path) { REAL(int, "rmdir", const char *); char buf[PATH_MAX]; return real(Redirect(path, buf, sizeof buf)); }
EXPORT int unlink(const char *path) { REAL(int, "unlink", const char *); char buf[PATH_MAX]; return real(Redirect(path, buf, sizeof buf)); }
EXPORT int remove(const char *path) { REAL(int, "remove", const char *); char buf[PATH_MAX]; return real(Redirect(path, buf, sizeof buf)); }
EXPORT int chdir(const char *path) {
    REAL(int, "chdir", const char *);
    char buf[PATH_MAX];
    const char *p = Redirect(path, buf, sizeof buf);
    return real(p);
}
// Mac games derive their folders from the executable path; report the Mac layout like
// -[NSBundle executablePath] does (the real binary sits at the bundle root, see convert_app.py).
EXPORT int _NSGetExecutablePath(char *out, uint32_t *size) {
    REAL(int, "_NSGetExecutablePath", char *, uint32_t *);
    char exe[PATH_MAX]; uint32_t n = sizeof exe;
    if (real(exe, &n) != 0) {
        int r = real(out, size);
        FMTracePath(FMExe, r ? FMOther : FMPathKindOf(out), !r, 0);
        return r;
    }
    NSString *root = NSBundle.mainBundle.infoDictionary[@"SHIMMacRoot"];
    NSString *path = @(exe);
    if (root) path = [NSString stringWithFormat:@"%@/%@/Contents/MacOS/%@",
                      path.stringByDeletingLastPathComponent, root, path.lastPathComponent];
    const char *c = path.fileSystemRepresentation;
    if (strlen(c) + 1 > *size) {
        *size = (uint32_t)strlen(c) + 1;
        FMTracePath(FMExe, FMPathKindOf(c), 0, 0); // size query, no errno contract
        return -1;
    }
    strlcpy(out, c, *size);
    FMTracePath(FMExe, FMPathKindOf(c), 1, 0);
    return 0;
}
// Foundation's chdir doesn't come through the export above (No Man's Sky: changeCurrentDirectoryPath:
// <bundle>/Contents/Resources/GAMEDATA, then opens gpu.cfg relative to it).
// Leave Foundation file existence checks alone during NSBundle initialisation.
// Redirect C file access only inside this development build.
EXPORT int rename(const char *a, const char *b) {
    REAL(int, "rename", const char *, const char *);
    char b1[PATH_MAX], b2[PATH_MAX]; return real(Redirect(a, b1, sizeof b1), Redirect(b, b2, sizeof b2));
}
EXPORT char *shim_realpath(const char *path, char *out) __asm__("_realpath$DARWIN_EXTSN");
char *shim_realpath(const char *path, char *out) {
    REAL(char *, "realpath$DARWIN_EXTSN", const char *, char *);
    enum FMPathKind kind = FMPathKindOf(path);
    char buf[PATH_MAX];
    char *result = real(Redirect(path, buf, sizeof buf), out);
    FMTracePath(FMRealpath, kind, result != NULL, errno);
    return result;
}

// Only map the Mac executable for a volume read.
EXPORT int statfs(const char *path, struct statfs *result) {
    int saved = errno;
    REAL(int, "statfs", const char *, struct statfs *);
    errno = saved;
    const char *actual = FMVolumePath(path);
    errno = saved;
    int r = real(actual, result);
    FMTracePath(FMStatFS, FMPathKindOf(actual), !r, errno);
    return r;
}
