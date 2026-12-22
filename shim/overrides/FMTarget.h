#ifndef FM_TARGET_H
#define FM_TARGET_H
// Trace only. Include once in the production Metal adapter. No labels,
// pointers or pixels. The associated record never retains its texture.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <stdatomic.h>
#include <stdio.h>

static char fmRTKey;
static atomic_uint fmRTSequence, fmRTLive, fmRTEvent;
@interface FMRTProbe : NSObject {
@public
    unsigned number;
    atomic_uint passes, generated, reads, writes;
}
@end
@implementation FMRTProbe
- (void)dealloc {
    unsigned live=atomic_fetch_sub(&fmRTLive,1)-1;
    if (number<=48)
        fprintf(stderr,"FM27 RT release id=%u live=%u pass=%u gen=%u out=%u in=%u\n",
                number,live,atomic_load(&passes),atomic_load(&generated),atomic_load(&reads),atomic_load(&writes));
}
@end
static inline bool fmRTMatches(MTLTextureDescriptor *d) {
    return d.width==2048 && d.height==2048 && d.textureType==MTLTextureType2D &&
        d.mipmapLevelCount==12 && d.storageMode==MTLStorageModeShared &&
        d.usage==(MTLTextureUsageShaderRead|MTLTextureUsageRenderTarget) &&
        d.depth==1 && d.sampleCount==1 && d.arrayLength==1 &&
        (d.pixelFormat==MTLPixelFormatRGBA8Unorm || d.pixelFormat==MTLPixelFormatRGBA8Unorm_sRGB);
}
static inline void fmTargetAttach(id t,MTLTextureDescriptor *d) {
    if (!t || !fmRTMatches(d) || objc_getAssociatedObject(t,&fmRTKey)) return;
    FMRTProbe *probe=[FMRTProbe new];
    if (!probe) return;
    probe->number=atomic_fetch_add(&fmRTSequence,1)+1;
    unsigned live=atomic_fetch_add(&fmRTLive,1)+1;
    objc_setAssociatedObject(t,&fmRTKey,probe,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (probe->number<=48)
        fprintf(stderr,"FM27 RT create id=%u fmt=%u live=%u\n",probe->number,(unsigned)d.pixelFormat,live);
}
static inline FMRTProbe *fmRTInfo(id texture) {
    if (!texture || !atomic_load(&fmRTLive)) return nil;
    return objc_getAssociatedObject(texture,&fmRTKey);
}
static inline unsigned fmRTNext(void) {
    unsigned index=atomic_fetch_add(&fmRTEvent,1)+1;
    return index<=240 ? index : 0;
}
static inline void fmTargetGenerate(id t) {
    FMRTProbe *p=fmRTInfo(t);
    if (!p || atomic_fetch_add(&p->generated,1)>=2) return;
    unsigned event=fmRTNext();
    if (event) fprintf(stderr,"FM27 RT #%u gen id=%u pass=%u\n",event,p->number,atomic_load(&p->passes));
}
static inline void fmTargetInput(id t,NSUInteger level,bool cpu) {
    FMRTProbe *p=fmRTInfo(t);
    if (!p || atomic_fetch_add(&p->writes,1)>=3) return;
    unsigned event=fmRTNext();
    if (event) fprintf(stderr,"FM27 RT #%u %s id=%u level=%u\n",event,cpu?"cpu":"buffer",p->number,(unsigned)level);
}
typedef id (*FMRTStart)(id,SEL,MTLRenderPassDescriptor *);
static FMRTStart fmRTOriginalStart;
static id fmRTStart(id cb,SEL cmd,MTLRenderPassDescriptor *d) {
    if (atomic_load(&fmRTLive)) {
        for (NSUInteger slot=0;slot<8;slot++) {
            MTLRenderPassColorAttachmentDescriptor *a=d.colorAttachments[slot];
            FMRTProbe *p=fmRTInfo(a.texture);
            if (!p || atomic_fetch_add(&p->passes,1)>=3) continue;
            unsigned e=fmRTNext();
            if (e) fprintf(stderr,"FM27 RT #%u pass id=%u slot=%u level=%u load=%u store=%u depth=%d stencil=%d resolve=%d area=%ux%u\n",
                   e,p->number,(unsigned)slot,(unsigned)a.level,(unsigned)a.loadAction,(unsigned)a.storeAction,
                   d.depthAttachment.texture!=nil,d.stencilAttachment.texture!=nil,a.resolveTexture!=nil,
                   (unsigned)d.renderTargetWidth,(unsigned)d.renderTargetHeight);
        }
    }
    return fmRTOriginalStart(cb,cmd,d);
}
static void fmRTCopy(const char *kind,id<MTLTexture> src,NSUInteger ss,NSUInteger sl,
                     id<MTLTexture> dst,NSUInteger ds,NSUInteger dl,NSUInteger count,MTLSize size) {
    FMRTProbe *a=fmRTInfo(src), *b=fmRTInfo(dst);
    bool report=false;
    if (a && atomic_fetch_add(&a->reads,1)<3) report=true;
    if (b && atomic_fetch_add(&b->writes,1)<3) report=true;
    if (!report) return;
    unsigned e=fmRTNext();
    if (e) fprintf(stderr,"FM27 RT #%u %s src=%u[%u,%u] dst=%u[%u,%u] levels=%u rect=%ux%u fmt=%u/%u\n",
            e,kind,a?a->number:0,(unsigned)ss,(unsigned)sl,b?b->number:0,(unsigned)ds,(unsigned)dl,
            (unsigned)count,(unsigned)size.width,(unsigned)size.height,(unsigned)src.pixelFormat,(unsigned)dst.pixelFormat);
}
static void (*fmRTOriginalRegion)(id,SEL,id,NSUInteger,NSUInteger,MTLOrigin,MTLSize,id,NSUInteger,NSUInteger,MTLOrigin);
static void fmRTRegion(id enc,SEL cmd,id src,NSUInteger ss,NSUInteger sl,MTLOrigin o,MTLSize size,
                       id dst,NSUInteger ds,NSUInteger dl,MTLOrigin dest) {
    fmRTCopy("region",src,ss,sl,dst,ds,dl,1,size);
    fmRTOriginalRegion(enc,cmd,src,ss,sl,o,size,dst,ds,dl,dest);
}
static void (*fmRTOriginalLevels)(id,SEL,id,NSUInteger,NSUInteger,id,NSUInteger,NSUInteger,NSUInteger,NSUInteger);
static void fmRTLevels(id enc,SEL cmd,id src,NSUInteger ss,NSUInteger sl,id dst,
                       NSUInteger ds,NSUInteger dl,NSUInteger slices,NSUInteger levels) {
    fmRTCopy("levels",src,ss,sl,dst,ds,dl,levels,(MTLSize){0});
    fmRTOriginalLevels(enc,cmd,src,ss,sl,dst,ds,dl,slices,levels);
}
static void (*fmRTOriginalWhole)(id,SEL,id,id);
static void fmRTWhole(id enc,SEL cmd,id src,id dst) {
    fmRTCopy("whole",src,0,0,dst,0,0,0,(MTLSize){0});
    fmRTOriginalWhole(enc,cmd,src,dst);
}
static IMP fmRTInstallOne(id instance,SEL selector,IMP hook) {
    Method m=class_getInstanceMethod(object_getClass(instance),selector);
    if (!m || method_getImplementation(m)==hook) return NULL;
    return method_setImplementation(m,hook);
}
static inline void fmTargetInstall(id cb,id enc) {
    static atomic_bool installed;
    if (!cb || !enc || atomic_exchange(&installed,true)) return;
    fmRTOriginalStart=(FMRTStart)fmRTInstallOne(cb,@selector(renderCommandEncoderWithDescriptor:),(IMP)fmRTStart);
    fmRTOriginalRegion=(__typeof__(fmRTOriginalRegion))fmRTInstallOne(enc,
        @selector(copyFromTexture:sourceSlice:sourceLevel:sourceOrigin:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:),(IMP)fmRTRegion);
    fmRTOriginalLevels=(__typeof__(fmRTOriginalLevels))fmRTInstallOne(enc,
        @selector(copyFromTexture:sourceSlice:sourceLevel:toTexture:destinationSlice:destinationLevel:sliceCount:levelCount:),(IMP)fmRTLevels);
    fmRTOriginalWhole=(__typeof__(fmRTOriginalWhole))fmRTInstallOne(enc,@selector(copyFromTexture:toTexture:),(IMP)fmRTWhole);
    fprintf(stderr,"FM27 RT observing render=%d region=%d levels=%d whole=%d\n",
            !!fmRTOriginalStart,!!fmRTOriginalRegion,!!fmRTOriginalLevels,!!fmRTOriginalWhole);
}
#endif
