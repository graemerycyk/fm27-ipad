// iPad audio output for desktop FMOD. No recording, route, volume or category changes.
#import <AudioToolbox/AudioToolbox.h>
#import <dispatch/dispatch.h>
#include <dlfcn.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

static void *toolbox(const char *name) {
    static void *h;
    static dispatch_once_t once;
    dispatch_once(&once,^{
        h=dlopen("/System/Library/Frameworks/AudioToolbox.framework/AudioToolbox",RTLD_LOCAL|RTLD_NOW);
    });
    return h?dlsym(h,name):NULL;
}
#define REAL_AU(fn,failure) \
    __typeof__(&fn) call=(__typeof__(&fn))toolbox(#fn); \
    if(!call || call==&fn) return failure

static OSStatus note(const char *what, UInt32 prop, OSStatus r) {
    static atomic_uint counts[2];
    if(atomic_fetch_add(&counts[!!r],1)<48)
        fprintf(stderr,"FMAUDIO %s prop=%u status=%d\n",what,(unsigned)prop,(int)r);
    return r;
}
static bool isIO(AudioUnit unit) {
    AudioComponent c=AudioComponentInstanceGetComponent(unit);
    AudioComponentDescription d={0};
    return c && AudioComponentGetDescription(c,&d)==noErr &&
           d.componentType==kAudioUnitType_Output && d.componentSubType==kAudioUnitSubType_RemoteIO;
}
static bool desktopOutput(const AudioComponentDescription *d) {
    if(d->componentType!=kAudioUnitType_Output)return false;
    UInt32 v=d->componentSubType;
    return v=='ahal' || v=='def ' || v=='sys ';
}
AudioComponent AudioComponentFindNext(AudioComponent previous, const AudioComponentDescription *description) {
    REAL_AU(AudioComponentFindNext,NULL);
    if(!desktopOutput(description)) return call(previous,description);
    AudioComponentDescription d=*description;
    d.componentSubType=kAudioUnitSubType_RemoteIO;
    AudioComponent result=call(previous,&d);
    note("find-output",0,result ? 0 : kAudioUnitErr_NoConnection);
    return result;
}
OSStatus AudioComponentInstanceNew(AudioComponent component,AudioComponentInstance *out) {
    REAL_AU(AudioComponentInstanceNew,kAudioUnitErr_Uninitialized);
    return note("new",0,call(component,out));
}
OSStatus AudioUnitSetProperty(AudioUnit unit,AudioUnitPropertyID prop,AudioUnitScope scope,AudioUnitElement element,
                              const void *inData,UInt32 size) {
    REAL_AU(AudioUnitSetProperty,kAudioUnitErr_Uninitialized);
    if(prop==2000 && isIO(unit)) {
        // The desktop device ID 2 is the current output. RemoteIO follows that
        // route automatically. Do not let the caller choose a different device.
        UInt32 dev=0;
        if(size==sizeof(dev) && inData)memcpy(&dev,inData,sizeof(dev));
        return note("current-output",prop,dev==2 ? noErr : kAudioUnitErr_InvalidPropertyValue);
    }
    if(prop==kAudioOutputUnitProperty_EnableIO && scope==kAudioUnitScope_Input && element==1) {
        UInt32 enable=1;
        if(inData && size==sizeof enable)memcpy(&enable,inData,sizeof enable);
        if(enable)return note("no-input",prop,kAudioUnitErr_Unauthorized);
    }
    return note("set",prop,call(unit,prop,scope,element,inData,size));
}
OSStatus AudioUnitGetProperty(AudioUnit unit,AudioUnitPropertyID prop,AudioUnitScope scope,AudioUnitElement element,
                              void *data,UInt32 *size) {
    REAL_AU(AudioUnitGetProperty,kAudioUnitErr_Uninitialized);
    if(prop==2000 && isIO(unit)) {
        UInt32 dev=2;
        if(*size<sizeof(dev)) return kAudioUnitErr_InvalidPropertyValue;
        *size=sizeof(dev);memcpy(data,&dev,sizeof(dev));
        return note("get-output",prop,noErr);
    }
    return note("get",prop,call(unit,prop,scope,element,data,size));
}
OSStatus AudioUnitInitialize(AudioUnit unit) {
    REAL_AU(AudioUnitInitialize,kAudioUnitErr_Uninitialized);
    return note("initialize",0,call(unit));
}
// Count callback activity only. Never read or retain audio samples.
static atomic_uint frames;
static OSStatus rendered(void *user,AudioUnitRenderActionFlags *flags,const AudioTimeStamp *ts,
                         UInt32 bus,UInt32 n,AudioBufferList *data) {
    (void)user; (void)ts; (void)bus; (void)data;
    if(*flags&kAudioUnitRenderAction_PostRender)atomic_fetch_add_explicit(&frames,n,memory_order_relaxed);
    return noErr;
}
OSStatus AudioOutputUnitStart(AudioUnit unit) {
    REAL_AU(AudioOutputUnitStart,kAudioUnitErr_Uninitialized);
    bool output=isIO(unit);
    if (output) {
        AudioUnitRemoveRenderNotify(unit,rendered,NULL);
        note("observe",0,AudioUnitAddRenderNotify(unit,rendered,NULL));
    }
    OSStatus result=call(unit);
    if(output && result==noErr) {
        unsigned start=atomic_load(&frames);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
            fprintf(stderr,"FMAUDIO frames in 3s=%u\n",atomic_load(&frames)-start);
        });
    }
    return note("start",0,result);
}
