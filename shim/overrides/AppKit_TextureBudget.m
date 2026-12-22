// Apply the Unity graphics preference only while the player is starting.
// A live quality change can cause Unity to re-upload resident textures.
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <os/proc.h>
#include <stdio.h>
#include "FMTextureBudget.h"

typedef struct {
    void *(*domain_get)(void);
    void *(*thread_current)(void);
    const void **(*domain_get_assemblies)(const void *,size_t *);
    const void *(*assembly_get_image)(const void *);
    const char *(*image_get_name)(const void *);
    void *(*class_from_name)(const void *,const char *,const char *);
    const void *(*class_get_method_from_name)(void *,const char *,int);
    void *(*runtime_invoke)(const void *,void *,void **,void **);
    void *(*object_unbox)(void *);
    const void *getLimit, *setLimit;
    const void *getDiscard, *setDiscard, *getQuality;
    void *(*resolve)(const char *);
} FMQualityAPI;

static void *loadedFramework(NSString *file) {
    NSString *dir=NSBundle.mainBundle.privateFrameworksPath;
    if (!dir.length) return NULL;
    return dlopen([dir stringByAppendingPathComponent:file].fileSystemRepresentation,RTLD_LAZY|RTLD_NOLOAD);
}
static BOOL findQualityAPI(FMQualityAPI *api,void *h) {
#define GET(name) do { api->name=dlsym(h,"il2cpp_" #name); if(!api->name) return NO; } while(0)
    GET(domain_get); GET(thread_current); GET(domain_get_assemblies);
    GET(assembly_get_image); GET(image_get_name); GET(class_from_name);
    GET(class_get_method_from_name); GET(runtime_invoke); GET(object_unbox);
#undef GET
    void *domain=api->domain_get();
    if(!domain || !api->thread_current()) return NO;
    size_t count=0;
    const void **assemblies=api->domain_get_assemblies(domain,&count);
    if(!assemblies || count>16384) return NO;
    for(size_t i=0;i<count;i++) {
        if(!assemblies[i]) continue;
        const void *image=api->assembly_get_image(assemblies[i]);
        const char *name=image ? api->image_get_name(image) : NULL;
        if(!name || (strcmp(name,"UnityEngine.CoreModule.dll") && strcmp(name,"UnityEngine.CoreModule"))) continue;
        void *quality=api->class_from_name(image,"UnityEngine","QualitySettings");
        if(!quality) return NO;
        api->getLimit=api->class_get_method_from_name(quality,"get_globalTextureMipmapLimit",0);
        api->setLimit=api->class_get_method_from_name(quality,"set_globalTextureMipmapLimit",1);
        api->getQuality=api->class_get_method_from_name(quality,"GetQualityLevel",0);
        void *texture=api->class_from_name(image,"UnityEngine","Texture");
        if (texture) {
            api->getDiscard=api->class_get_method_from_name(texture,"get_streamingTextureDiscardUnusedMips",0);
            api->setDiscard=api->class_get_method_from_name(texture,"set_streamingTextureDiscardUnusedMips",1);
        }
        api->resolve=dlsym(h,"il2cpp_resolve_icall");
        return api->getLimit && api->setLimit;
    }
    return NO;
}
static int32_t currentLimit(FMQualityAPI *api) {
    void *exception=NULL;
    void *boxed=api->runtime_invoke(api->getLimit,NULL,NULL,&exception);
    if (exception || !boxed) return -1;
    int32_t *value=api->object_unbox(boxed);
    return value && *value>=0 && *value<=31 ? *value : -1;
}
static int readDiscard(FMQualityAPI *api) {
    void *exception=NULL;
    if(!api->getDiscard) return -1;
    void *boxed=api->runtime_invoke(api->getDiscard,NULL,NULL,&exception);
    if(exception || !boxed) return -1;
    const uint8_t *value=api->object_unbox(boxed);
    return value && *value<2 ? *value : -1;
}
static void samplerStatus(FMQualityAPI *api, double age, BOOL configure) {
    int discard=readDiscard(api);
    if(configure && discard==0 && api->setDiscard) {
        uint8_t enabled=1;
        void *params[]={&enabled}, *exception=NULL;
        api->runtime_invoke(api->setDiscard,NULL,params,&exception);
        discard=exception ? -1 : readDiscard(api);
    }
    int quality=-1;
    if(api->getQuality) {
        void *exception=NULL;
        void *boxed=api->runtime_invoke(api->getQuality,NULL,NULL,&exception);
        if(boxed && !exception) {
            const int32_t *value=api->object_unbox(boxed);
            if(value) quality=*value;
        }
    }
    // Read only scalar graphics statistics. No per-texture enumeration,
    // object names, GPU readbacks or user data.
    long long current=-1, fixed=-1, streamed=-1;
    if(api->resolve) {
        uint64_t (*now)(void)=api->resolve("UnityEngine.Texture::get_currentTextureMemory()");
        uint64_t (*nonstream)(void)=api->resolve("UnityEngine.Texture::get_nonStreamingTextureMemory()");
        uint64_t (*count)(void)=api->resolve("UnityEngine.Texture::get_streamingTextureCount()");
        if(now) current=(long long)(now()>>20);
        if(nonstream) fixed=(long long)(nonstream()>>20);
        if(count) streamed=(long long)count();
    }
    fprintf(stderr,"FM27 graphics age=%.1f quality=%d discard=%d currentMiB=%lld fixedMiB=%lld streamedCount=%lld\n",
            age,quality,discard,current,fixed,streamed);
}
static void checkLimit(double started) {
    static unsigned writes;
    static BOOL observed;
    static int32_t prior=-1;
    const double age=NSProcessInfo.processInfo.systemUptime-started;
    if(age>625 || !NSThread.isMainThread) return;
    const uint64_t physical=NSProcessInfo.processInfo.physicalMemory>>20;
    if (physical>7168 || !physical) return;
    BOOL active=UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
    void *plugin=active ? loadedFramework(@"game_plugin.dylib") : NULL;
    void *assembly=plugin ? loadedFramework(@"GameAssembly.dylib") : NULL;
    FMQualityAPI api={0};
    BOOL ready=assembly && findQualityAPI(&api,assembly);
    if(ready) {
        int32_t before=currentLimit(&api), after=before;
        uint64_t freeMiB=os_proc_available_memory()>>20;
        BOOL change=FMShouldLimit(before,physical,freeMiB,age,writes);
        if(change) {
            int32_t target=FMTargetMip;
            void *params[]={&target}, *exception=NULL;
            writes++;
            api.runtime_invoke(api.setLimit,NULL,params,&exception);
            after=exception ? -1 : currentLimit(&api);
            if(after<FMTargetMip) writes=2;
        }
        static double lastStatus;
        if(!observed || change || before!=prior || age-lastStatus>=15 || freeMiB<1300) {
            lastStatus=age;
            samplerStatus(&api,age,(!observed || change) && age<=FMStartupWindow && freeMiB>=2048 && after>=0);
            fprintf(stderr,"FM27 TEX mip age=%.1f before=%d target=%d actual=%d free=%llu writes=%u\n",
                    age,before,FMTargetMip,after,(unsigned long long)freeMiB,writes);
        }
        observed=YES;
        prior=after;
    }
    if(assembly) dlclose(assembly);
    if(plugin) dlclose(plugin);
    if(age>=600 || (!observed && age>=FMStartupWindow) || (observed && prior<0)) {
        if(!observed) fprintf(stderr,"FM27 TEX startup unavailable active=%d plugin=%d assembly=%d\n",
                              active,plugin!=NULL,assembly!=NULL);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (observed ? 5 : 1)*NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{ checkLimit(started); });
}
void FMStartTextureBudget(void) {
    static dispatch_once_t once;
    dispatch_once(&once,^{
        if (![NSBundle.mainBundle.bundleIdentifier hasSuffix:@".fm27dev"]) return;
        double start=NSProcessInfo.processInfo.systemUptime;
        fprintf(stderr,"FM27 TEX startup scheduled\n");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(), ^{checkLimit(start);});
    });
}
