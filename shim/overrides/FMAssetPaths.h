#ifndef FM_ASSET_PATHS
#define FM_ASSET_PATHS
#include <string.h>
#include <strings.h>

enum AssetRoot { OutsideAssets, SimulationResources, SharedResources, SharedParent };
static int assetPrefix(const char *s, const char *prefix) {
    size_t n = strlen(prefix);
    return !strncasecmp(s,prefix,n) && (s[n]=='/' || !s[n]);
}

// The desktop plug-in probes for data/ and shared/ alongside its executable
// before resolving special folders.xml. Limit these aliases to this app.
static enum AssetRoot assetLocation(const char *path, const char **tail) {
    if (!path || !*path || strcasestr(path,"/Documents/") || strcasestr(path,"/Library/Application Support/"))
        return OutsideAssets;
    const char *s=path;
    while(s[0]=='.' && s[1]=='/')s+=2;
    const char *app=strcasestr(s,"/FM27.app/");
    if (app) {
        s=app+strlen("/FM27.app/");
        if(!strncasecmp(s,"Frameworks/",11))s+=11;
        if(!strncmp(s,"../",3))s+=3;
    }
    const char *r=strcasestr(s,"/Resources/");
    if(r && (strcasestr(s,"game_plugin.bundle/") || assetPrefix(r+1,"Resources/data/game_simulation") || assetPrefix(r+1,"Resources/shared/data")))
        s=r+strlen("/Resources/");
    if (app && !strncasecmp(s,"Resources/",10))s+=10;
    if(strstr(s,"../") || (strlen(s)>=3 && !strcmp(s+strlen(s)-3,"/..")))return OutsideAssets;
    enum AssetRoot kind=OutsideAssets;
    if(assetPrefix(s,"shared/data")){
        kind=SharedResources;s+=strlen("shared/data");
    } else if(assetPrefix(s,"data/sianim") || assetPrefix(s,"data/sicomps") ||
              assetPrefix(s,"data/database") || assetPrefix(s,"data/shared/tables") ||
              assetPrefix(s,"data/shared/tables.fmf")){
        kind=SharedResources;s+=strlen("data");
    } else if(assetPrefix(s,"data/game_simulation") || (app && assetPrefix(s,"data"))){
        kind=SimulationResources;s+=strlen("data");
    } else if(assetPrefix(s,"skeletons") || (app && (assetPrefix(s,"sianim") ||
            assetPrefix(s,"database") || assetPrefix(s,"sicomps") ||
            assetPrefix(s,"shared/tables") || assetPrefix(s,"shared/tables.fmf") ||
            assetPrefix(s,"editor.fmf") || assetPrefix(s,"simatch.fmf") || assetPrefix(s,"simatchshared.fmf")))){
        kind=SharedResources;
    } else if(app && assetPrefix(s,"shared")){
        kind=SharedParent;s+=strlen("shared");
    } else if(app && assetPrefix(s,"game_simulation")){
        kind=SimulationResources;
    }
    if(kind==SharedResources && assetPrefix(s,"/sianim/animation/skeletons"))
        s+=strlen("/sianim/animation");
    if(kind!=OutsideAssets)*tail=s;
    return kind;
}
#endif
