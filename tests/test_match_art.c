#include "FMMatchArt.h"
#include <assert.h>
#include <stdio.h>

#define HOME "/var/mobile/Containers/Data/Application/test"
#define APP "/private/var/containers/Bundle/Application/test/FM27.app"
#define AA "/Documents/FM27Assets/StreamingAssets/aa/"
#define SUB AA "StandaloneOSX/"
#define VIRTUAL "/Mac/Contents/Resources/Data/StreamingAssets/aa/StandaloneOSX/"
#define LEAF "art-kit_12ab.bundle"
#define CHECK(path) FMArtLeaf(path, HOME, APP "/")
static int dirMode = S_IFDIR, fileMode = S_IFREG;
static int inspect(const char *s, struct stat *st) {
    *st = (struct stat){ .st_mode = !strcmp(s, "dir") ? dirMode : fileMode };
    return !strcmp(s, "missing") ? -1 : 0;
}
int main(void) {
    assert(!strcmp(CHECK(HOME SUB LEAF), LEAF));
    assert(!strcmp(CHECK("/private" HOME SUB LEAF), LEAF));
    assert(!strcmp(CHECK(APP VIRTUAL LEAF), LEAF));
    assert(!strcmp(CHECK(HOME SUB "match-pitch.bundle"), "match-pitch.bundle"));
    assert(!strcmp(CHECK(HOME AA "catalog.bin"), "catalog.bin"));
    assert(!strcmp(CHECK(APP "/Mac/Contents/Resources/Data/StreamingAssets/aa/catalog.bin"), "catalog.bin"));
    assert(!strcmp(CHECK(APP "/mac/contents/resources/data/streamingassets/AA/catalog.bin"), "catalog.bin"));
    assert(!strcmp(CHECK(APP "/mac/contents/resources/data/streamingassets/AA/standaloneosx/" LEAF), LEAF));
    assert(CHECK(HOME SUB "graphics_assets_all.bundle"));
    assert(CHECK(HOME SUB "ui-backgrounds_assets_.bundle"));
    assert(CHECK(APP VIRTUAL "ui-backgrounds_assets_common.bundle"));
    assert(CHECK(HOME SUB "scenes_scenes_matchplayback.bundle"));
    assert(!CHECK(HOME SUB "scenes_scenes_matchplayback2.bundle"));
    assert(!CHECK(HOME SUB "ui-backgrounds_assets_2x.bundle"));
    assert(!CHECK(APP VIRTUAL "ui-iconspriteatlases_assets_2x.bundle"));
    assert(CHECK(APP VIRTUAL "graphics_assets_all.bundle"));
    assert(!CHECK(HOME SUB "graphics_assets_other.bundle"));
    assert(!CHECK(HOME SUB "graphics_assets_all.bundle.bin"));
    assert(!CHECK(APP VIRTUAL "catalog.bin"));
    assert(!CHECK(HOME SUB "catalog.bin"));
    assert(!CHECK(HOME AA "Catalog.bin"));
    assert(!CHECK(HOME AA "catalog.bin.bin"));
    assert(!CHECK(HOME AA "catalog.bin/other"));
    assert(!CHECK(HOME AA "foo/catalog.bin"));
    assert(!CHECK(HOME AA LEAF));
    assert(!CHECK(HOME AA "../aa/catalog.bin"));
    assert(!CHECK(HOME "/Documents/catalog.bin"));
    assert(!CHECK("/other/FM27.app/Mac/Contents/Resources/Data/StreamingAssets/aa/catalog.bin"));
    assert(CHECK(HOME SUB "scenes_scenes_changingroomstandard.bundle"));
    assert(CHECK(HOME SUB "shaders_assets_fm_environment_blendableskybox.bundle"));
    assert(!CHECK(HOME SUB "shaders_assets_other.bundle"));
    assert(!CHECK(NULL) && !CHECK("other/" LEAF));
    assert(!CHECK("/other/test" SUB LEAF));
    assert(!CHECK(HOME "2" SUB LEAF));
    assert(!CHECK(HOME "/Documents/FM27.app" VIRTUAL LEAF));
    assert(!CHECK(HOME SUB "nested/" LEAF));
    assert(!CHECK(HOME SUB "../" LEAF));
    assert(!CHECK(HOME SUB "art-../" LEAF));
    assert(!CHECK(HOME SUB "art-foo\\bar.bundle"));
    assert(!CHECK(HOME SUB "art-new\nline.bundle"));
    assert(!CHECK(HOME SUB "art-kit.bundle.bin"));
    assert(!CHECK(HOME SUB "art-kit.bundle/"));
    assert(!CHECK(HOME SUB "other.bundle"));
    assert(!CHECK(HOME SUB "match-file.fm"));
    assert(!CHECK(HOME "/Documents/games/" LEAF));
    assert(FMArtReadFlags(O_RDONLY | O_CLOEXEC));
    assert(!FMArtReadFlags(O_TRUNC) && !FMArtReadFlags(O_APPEND));
    assert(!FMArtReadFlags(O_RDWR) && !FMArtReadFlags(O_WRONLY) && !FMArtReadFlags(O_CREAT));
    assert(FMArtReadMode("rb") && FMArtReadMode("r") && !FMArtReadMode(NULL));
    assert(!FMArtReadMode("rb+") && !FMArtReadMode("w") && !FMArtReadMode("a"));
    assert(FMArtReadAccess(F_OK) && FMArtReadAccess(R_OK));
    assert(!FMArtReadAccess(W_OK|R_OK) && !FMArtReadAccess(X_OK));
    assert(FMArtRegular("dir", "file", inspect, inspect));
    assert(!FMArtRegular("dir", "missing", inspect, inspect));
    fileMode = S_IFLNK;
    assert(!FMArtRegular("dir", "file", inspect, inspect));
    fileMode = S_IFREG;
    dirMode = S_IFLNK;
    assert(!FMArtRegular("dir", "file", inspect, inspect));
    puts("FM27 MatchArt paths, read modes and regular file checks passed");
}
