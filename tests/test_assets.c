#include "FMAssetPaths.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
    const char *s=0;
    assert(assetLocation("data/sianim/animation/skeletons/male/skeleton.json",&s)==SharedResources);
    assert(!strcmp(s,"/skeletons/male/skeleton.json"));
    assert(assetLocation("/app/Frameworks/../Resources/shared/data/sianim/skeletons/config.xml",&s)==SharedResources);
    assert(!strcmp(s,"/sianim/skeletons/config.xml"));
    assert(assetLocation("/app/Resources/data/game_simulation/languages.fmf",&s)==SimulationResources);
    assert(!strcmp(s,"/game_simulation/languages.fmf"));
    assert(assetLocation("./shared/data/",&s)==SharedResources);
    assert(assetLocation("/app/Resources/Shared/Data/database",&s)==SharedResources);
    assert(assetLocation("/app/shared/data/../../elsewhere",&s)==OutsideAssets);
    assert(assetLocation("/app/Shared/Database",&s)==OutsideAssets);
    assert(assetLocation("/app/Contents/Resources/Data/StreamingAssets",&s)==OutsideAssets);
    assert(assetLocation("/app/Documents/shared/data/file",&s)==OutsideAssets);
    assert(assetLocation("/app/Library/Application Support/Sports Interactive/games/career.fm",&s)==OutsideAssets);
    assert(assetLocation("/x/FM27.app/Frameworks/data/",&s)==SimulationResources && !strcmp(s,"/"));
    assert(assetLocation("/x/FM27.app/Frameworks/shared/",&s)==SharedParent && !strcmp(s,"/"));
    assert(assetLocation("/x/FM27.app/Frameworks/shared/data/sianim/",&s)==SharedResources && !strcmp(s,"/sianim/"));
    assert(assetLocation("/x/FM27.app/Frameworks/shared/data/shared/tables.fmf",&s)==SharedResources && !strcmp(s,"/shared/tables.fmf"));
    assert(assetLocation("/x/FM27.app/Frameworks/game_simulation/",&s)==SimulationResources && !strcmp(s,"game_simulation/"));
    assert(assetLocation("/x/FM27.app/Frameworks/sianim/",&s)==SharedResources && !strcmp(s,"sianim/"));
    assert(assetLocation("/x/FM27.app/Frameworks/libsteam_api.dylib",&s)==OutsideAssets);
    assert(assetLocation("/x/FM27.app/Mac/Contents/Resources/Data/StreamingAssets/foo",&s)==OutsideAssets);
    puts("FM27 asset routing tests passed.");
}
