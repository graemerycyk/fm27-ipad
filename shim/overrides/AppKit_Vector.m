// An ARM64 arithmetic compatibility test for a local development build.
// Emulate EOR3 and the full-width vector form of UDOT. No executable memory allocation or changes to instructions.
#include <stdint.h>
#include "FMDotProduct.h"
#include <stdbool.h>
#include <string.h>
#include <stdatomic.h>
#include <dlfcn.h>
#include <mach-o/getsect.h>
#include <mach-o/dyld.h>

// The Mac launcher is small. Unity and the game plug-in supply almost all
// instructions, and some plug-ins load after the application has started.
// Keep dyld and all path handling out of the signal handler.
enum { imageCapacity = 64 };
static struct { atomic_uintptr_t first, limit; } ranges[imageCapacity];
static atomic_uintptr_t pluginStart;
_Static_assert(ATOMIC_POINTER_LOCK_FREE == 2, "Image lookups must be lock free");

static bool appImage(const char *exe, const char *path) {
    if (!exe || !path) return false;
    if (!strncmp(exe, "/private/var/", 13)) exe+=8;
    if (!strncmp(path, "/private/var/", 13)) path+=8;
    if (!strcmp(exe, path)) return true;
    const char *slash = strrchr(exe, '/');
    if (!slash) return false;
    size_t prefix = (size_t)(slash - exe) + 1;
    return !strncmp(exe, path, prefix) &&
        (!strncmp(path + prefix, "Frameworks/", sizeof("Frameworks/") - 1) ||
         !strncmp(path + prefix, "Mac/Contents/PlugIns/", sizeof("Mac/Contents/PlugIns/") - 1));
}
static void imageChange(const struct mach_header *image, bool add) {
    Dl_info info;
    if (!dladdr(image, &info) || !appImage(_dyld_get_image_name(0), info.dli_fname)) return;
    unsigned long bytes = 0;
    uintptr_t start = (uintptr_t)getsectiondata((const struct mach_header_64 *)image, "__TEXT", "__text", &bytes);
    if (!start || !bytes || bytes % 4 || start + bytes < start) return;
    for (unsigned i = 0; i < imageCapacity; ++i) {
        if (add && !atomic_load(&ranges[i].first)) {
            atomic_store(&ranges[i].limit, start + bytes);
            atomic_store(&ranges[i].first, start);
            if (strstr(info.dli_fname,"/Frameworks/game_plugin.dylib")) atomic_store(&pluginStart,start);
            return;
        }
        if (!add && atomic_load(&ranges[i].first) == start) {
            atomic_store(&ranges[i].first, 0);
            atomic_store(&ranges[i].limit, 0);
            if (atomic_load(&pluginStart)==start) atomic_store(&pluginStart,0);
            return;
        }
    }
}
static uintptr_t textLimit(uintptr_t pc) {
    if (pc & 3) return 0;
    for (unsigned i = 0; i < imageCapacity; ++i) {
        uintptr_t first = atomic_load(&ranges[i].first);
        if (!first || pc < first) continue;
        uintptr_t limit = atomic_load(&ranges[i].limit);
        if (pc < limit && first == atomic_load(&ranges[i].first)) return limit;
    }
    return 0;
}
typedef __uint128_t vec;
static bool eor3(uint32_t op, vec v[32]) {
    if ((op & 0xffe08000u) != 0xce000000u) return false;
    unsigned d=op&31u, n=(op>>5)&31u, a=(op>>10)&31u, m=(op>>16)&31u;
    v[d] = v[n] ^ v[m] ^ v[a];
    return true;
}
// Read at most 16 instructions inside the current image. Leave the first
// unrecognized instruction for native execution or the previous handler.
static inline unsigned handleBatch(const uint32_t *ops, uintptr_t available,
                                   vec v[32], bool allowXor, bool allowDot, bool *didDot) {
    unsigned i=0;
    while (i<16 && i<available) {
        uint32_t op=ops[i];
        if (allowXor && eor3(op,v)) { ++i; continue; }
        if (allowDot && fmUDot4S(op,v)) { *didDot=true; ++i; continue; }
        break;
    }
    return i;
}
#ifdef VECTOR_TEST
#include <assert.h>
#include <stdio.h>
#include <arm_neon.h>
int main(void) {
    const char *exe = "/app/FM27.app/FM27";
    assert(appImage(exe, exe));
    assert(appImage(exe, "/app/FM27.app/Frameworks/UnityPlayer.dylib"));
    assert(appImage(exe, "/app/FM27.app/Mac/Contents/PlugIns/game_plugin.bundle/Contents/MacOS/game_plugin"));
    assert(!appImage(exe, "/app/FM27.app.bak/Frameworks/UnityPlayer.dylib"));
    assert(!appImage(exe, "/System/Library/Frameworks/Metal.framework/Metal"));
    assert(appImage("/private/var/mobile/A/App.app/App","/var/mobile/A/App.app/Frameworks/game_plugin.dylib"));
    assert(!appImage("/private/var/mobile/A/App.app/App","/var/mobile/B/App.app/Frameworks/game_plugin.dylib"));
    const struct mach_header *image = _dyld_get_image_header(0);
    imageChange(image, true);
    uintptr_t here = (uintptr_t)&main;
    uintptr_t limit = textLimit(here);
    assert(limit > here && !textLimit(here + 1) && !textLimit(limit));
    imageChange(image, false);
    assert(!textLimit(here));
    vec v[32];
    for (unsigned i=0;i<32;i++) v[i]=(((vec)(i+19)*29163045)<<64) | ((i+1)*10111337);
    for(unsigned a=0;a<32;a++)for(unsigned m=0;m<32;m++)for(unsigned n=0;n<32;n++)for(unsigned d=0;d<32;d++){
        uint32_t op=0xce000000u | m<<16 | a<<10 | n<<5 | d;
        vec wanted=(vec)veor3q_u8((uint8x16_t)v[n],(uint8x16_t)v[m],(uint8x16_t)v[a]);
        assert(eor3(op,v) && (v[d]==wanted));
        v[d] ^= (vec)(op+1) << (d+1);
    }
    assert(!eor3(0xce200000,v) && !eor3(0xce008000,v) && !eor3(0xd503201f,v));
    const uint32_t ops[]={0x6e809422,0xce000000,0xd503201f,0x6e809422};
    bool didDot=false;
    v[0]=v[1]=~(vec)0; v[2]=0;
    assert(handleBatch(ops,4,v,true,false,&didDot)==0 && !didDot);
    assert(handleBatch(ops,1,v,true,true,&didDot)==1 && didDot);
    assert((uint32_t)v[2]==260100);
    assert(handleBatch(ops,4,v,true,true,&didDot)==2 && (uint32_t)v[2]==520200);
    assert(handleBatch(ops+1,3,v,false,true,&didDot)==0);
    assert(handleBatch(ops,0,v,true,true,&didDot)==0);
    uint32_t many[17];
    for (unsigned j=0;j<17;++j) many[j]=ops[0];
    assert(handleBatch(many,17,v,true,true,&didDot)==16);
    puts("Mixed operations, feature selection, unknown instructions and batch limits passed.");
    puts("EOR3 reference test passed for all 1,048,576 combinations of 4 vector registers.");
}
#else
#if defined(__ARM_FEATURE_SHA3) || defined(__ARM_FEATURE_DOTPROD)
#error Compile the compatibility layer for the A12 CPU.
#endif
#include <signal.h>
#import <Foundation/Foundation.h>
#include <sys/ucontext.h>
#include <sys/sysctl.h>
#include <unistd.h>
#include <stdio.h>
#include <errno.h>
static void added(const struct mach_header *image, intptr_t slide) { imageChange(image, true); }
static void removed(const struct mach_header *image, intptr_t slide) { imageChange(image, false); }
static atomic_uint batches;
static struct sigaction previous[4];
static atomic_uint prevIndex;
static bool needsAdapter, needsXor, needsDot;
static atomic_uint dotBatches;
_Static_assert(ATOMIC_INT_LOCK_FREE==2, "Counters must be lock free");
static void handleVector(int sig,siginfo_t *si,void *context) {
    int saved=errno;
    ucontext_t *u=context;
    mcontext_t state=u->uc_mcontext;
    uintptr_t pc=state->__ss.__pc;
    uintptr_t cursor=pc;
    uintptr_t limit = textLimit(pc);
    if (sig==SIGILL && si && limit) {
        bool didDot=false;
        unsigned handled=handleBatch((const uint32_t *)pc,(limit-pc)/4,
                                     state->__ns.__v,needsXor,needsDot,&didDot);
        cursor+=4u*handled;
        if(didDot && atomic_fetch_add_explicit(&dotBatches,1,memory_order_relaxed)==0) {
            static const char message[]="SHIM completed first vector UDOT batch\n";
            (void)write(STDERR_FILENO,message,sizeof(message)-1);
        }
    }
    if(cursor==pc) {
        static const char unknown[]="SHIM vector exception: unsupported instruction\n";
        static const char foreign[]="SHIM vector exception: outside app code\n";
        if(limit) (void)write(STDERR_FILENO,unknown,sizeof(unknown)-1);
        else (void)write(STDERR_FILENO,foreign,sizeof(foreign)-1);
        sigaction(sig,&previous[atomic_load(&prevIndex)],NULL);
        if (si && si->si_code<=0) raise(sig);
        errno=saved;
        return;
    }
    state->__ss.__pc=cursor;
    unsigned count=atomic_fetch_add_explicit(&batches,1,memory_order_relaxed);
    if(count==0){
        static const char message[]="SHIM completed first vector batch\n";
        (void)write(STDERR_FILENO,message,sizeof(message)-1);
    }
    errno=saved;
}
static bool installed(struct sigaction a) {
    return (a.sa_flags & SA_SIGINFO) && a.sa_sigaction==handleVector;
}
static void activate(bool early) {
    struct sigaction old={0};
    if(!needsAdapter || sigaction(SIGILL,NULL,&old) || installed(old) || old.sa_handler==SIG_IGN) return;
    if(early && old.sa_handler!=SIG_DFL) return;
    // Only chain an app-owned handler. Preserve the previous action for
    // every exception that this arithmetic adapter does not recognize.
    if(old.sa_handler!=SIG_DFL) {
        Dl_info owner={0};
        if(!dladdr((void*)old.sa_handler,&owner) || !appImage(_dyld_get_image_name(0),owner.dli_fname)) {
            fprintf(stderr,"SHIM SIGILL owner outside app left unchanged\n");
            return;
        }
    }
    unsigned i=atomic_load(&prevIndex)+1;
    if(i>=sizeof(previous)/sizeof(previous[0]))return;
    previous[i]=old;
    atomic_store(&prevIndex,i);
    struct sigaction action={0};
    sigemptyset(&action.sa_mask);
    action.sa_flags=SA_SIGINFO | (old.sa_flags & SA_ONSTACK);
    action.sa_sigaction=handleVector;
    if(!sigaction(SIGILL,&action,NULL)) fprintf(stderr,"SHIM A12 vector adapter ready for app and plug-ins\n");
}
__attribute__((constructor)) static void registerVector(void) {
    int feature=0;
    size_t sz=sizeof(feature);
    needsXor=sysctlbyname("hw.optional.arm.FEAT_SHA3",&feature,&sz,NULL,0)!=0 || !feature;
    feature=0; sz=sizeof(feature);
    needsDot=sysctlbyname("hw.optional.arm.FEAT_DotProd",&feature,&sz,NULL,0)!=0 || !feature;
    needsAdapter=needsXor || needsDot;
    if(!needsAdapter) return;
    _dyld_register_func_for_add_image(added);
    _dyld_register_func_for_remove_image(removed);
    activate(true);
}
void vectorStatus(void) {
    struct sigaction current={0};
    if(sigaction(SIGILL,NULL,&current))return;
    unsigned n=0;
    for (unsigned i=0; i<imageCapacity; i++)n+=atomic_load(&ranges[i].first)!=0;
    fprintf(stderr,"SHIM vector adapter active=%d dot=%d batches=%u images=%u plugin=%d need=%d default=%d\n",installed(current),needsDot,atomic_load(&batches),n,textLimit(atomic_load(&pluginStart))!=0,needsAdapter,current.sa_handler==SIG_DFL);
}
void FMVectorAfterPlugin(void) {
    @synchronized([NSObject class]) {
        activate(false);
        vectorStatus();
    }
}
#endif
