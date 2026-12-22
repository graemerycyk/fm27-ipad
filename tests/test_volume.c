#include "FMVolumePath.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
    const char *image="/private/var/app/FM27.app/FM27";
    const char *logical="/var/app/FM27.app/Mac/Contents/MacOS/FM27";
    assert(FMVolumeForExecutable(logical,image)==image);
    assert(FMVolumeForExecutable("/private/var/app/FM27.app/Mac/Contents/MacOS/FM27",image)==image);
    assert(FMVolumeForExecutable(logical,NULL)==logical);
    assert(FMVolumeForExecutable(NULL,image)==NULL);
    assert(FMVolumeForExecutable(logical,"/private/var/app/FM26.app/FM26")==logical);
    assert(FMVolumeForExecutable(logical,"/FM27")==logical);
    const char *cases[]={"","/","/var","/var/other/FM27.app/Mac/Contents/MacOS/FM27",
        "/var/app/FM27.app/Mac/Contents/MacOS/FM27.bak",
        "/var/app/FM27.app/Mac/Contents/MacOS/FM27/",
        "/var/app/FM27.app/Mac/Contents/Resources/Data",
        "/var/app/FM27.app/Mac/Contents/MacOS/FM26",
        "/var/app/FM27.app/Mac/Contents/MacOS/../MacOS/FM27",
        "/var/app/Library/Application Support/Sports Interactive/Football Manager 27/games/test.fm",0};
    for(int i=0;cases[i];i++)assert(FMVolumeForExecutable(cases[i],image)==cases[i]);
    puts("Volume path isolation tests passed.");
}
