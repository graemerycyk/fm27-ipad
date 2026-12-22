// Runtime texture conversion for Metal devices without BC sampling.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#include "BC.h"

#include <os/lock.h>
#include <stdio.h>

// Use reduced colour precision for large, single-slice linear textures.
// Keep sRGB, explicit views, render targets and small artwork at full precision.
static bool canUsePackedPixels(MTLTextureDescriptor *d, unsigned fmt) {
    const NSUInteger w=d.width, h=d.height;
    return (fmt == 130 || fmt == 132 || fmt == 134) &&
           d.textureType == MTLTextureType2D && d.arrayLength == 1 && d.depth == 1 &&
           d.sampleCount == 1 && w >= 128 && h >= 128 && w <= 16384 && h <= 16384 &&
           w*h >= 512u*512u &&
           (d.usage == MTLTextureUsageShaderRead || d.usage == MTLTextureUsageUnknown);
}

// Sum successful allocations, never live residency. Mipped and render-target
// bytes describe overlapping subsets. Staging is separate from texture bytes.
// Copy scalar fields only, without retaining a Metal resource or its label.
typedef struct {
    uint64_t textures, total, bc16, bc32, color8, srgb8, other, mipped, targets;
    uint64_t stages, staging;
} FMTextureTotals;
static FMTextureTotals totals;
static os_unfair_lock totalsLock = OS_UNFAIR_LOCK_INIT;
static bool totalsChanged;

static void recordTexture(uint64_t bytes, MTLPixelFormat format, bool converted,
                          NSUInteger levels, MTLTextureUsage usage) {
    os_unfair_lock_lock(&totalsLock);
    totals.textures++;
    totals.total += bytes;
    if (converted) {
        if (format == MTLPixelFormatA1BGR5Unorm || format == MTLPixelFormatABGR4Unorm)
            totals.bc16 += bytes;
        else totals.bc32 += bytes;
    } else if (format == MTLPixelFormatRGBA8Unorm || format == MTLPixelFormatBGRA8Unorm)
        totals.color8 += bytes;
    else if (format == MTLPixelFormatRGBA8Unorm_sRGB || format == MTLPixelFormatBGRA8Unorm_sRGB)
        totals.srgb8 += bytes;
    else totals.other += bytes;
    if (levels > 1) totals.mipped += bytes;
    if (usage & MTLTextureUsageRenderTarget) totals.targets += bytes;
    totalsChanged = true;
    os_unfair_lock_unlock(&totalsLock);
}
static void recordStaging(uint64_t bytes) {
    os_unfair_lock_lock(&totalsLock);
    totals.stages++;
    totals.staging += bytes;
    totalsChanged = true;
    os_unfair_lock_unlock(&totalsLock);
}
static bool snapshotTextureTotals(FMTextureTotals *out) {
    os_unfair_lock_lock(&totalsLock);
    bool changed = totalsChanged;
    if (changed) *out = totals;
    totalsChanged = false;
    os_unfair_lock_unlock(&totalsLock);
    return changed;
}
// Large native 2D color textures. All byte counters are cumulative allocation
// bytes. View means the descriptor permits views. Traffic counts API calls
// on mipmapped candidates, not GPU completions or guarantees of level coverage.
typedef struct {
    uint64_t count, single, full, partial, srgb, views, unknown, strict;
    uint64_t cpu[2], gpu[2], generated;
} FMMipTotals;
static FMMipTotals mipTotals;
static bool mipChanged;
static bool observeMipDescriptor(MTLTextureDescriptor *d, uint64_t bytes) {
    MTLPixelFormat fmt=d.pixelFormat;
    bool srgb=fmt==MTLPixelFormatRGBA8Unorm_sRGB || fmt==MTLPixelFormatBGRA8Unorm_sRGB;
    if (!srgb && fmt!=MTLPixelFormatRGBA8Unorm && fmt!=MTLPixelFormatBGRA8Unorm) return false;
    NSUInteger w=d.width,h=d.height,levels=d.mipmapLevelCount;
    MTLTextureUsage usage=d.usage;
    if (w<128 || h<128 || w>16384 || h>16384 || w*h<512u*512u || !levels ||
        d.textureType!=MTLTextureType2D || d.arrayLength!=1 || d.depth!=1 || d.sampleCount!=1 ||
        (usage!=MTLTextureUsageUnknown && usage!=MTLTextureUsageShaderRead &&
         usage!=(MTLTextureUsageShaderRead|MTLTextureUsagePixelFormatView))) return false;
    NSUInteger chain=1;
    for (NSUInteger n=MAX(w,h); n>1; n>>=1) chain++;
    os_unfair_lock_lock(&totalsLock);
    if (levels==1) mipTotals.single+=bytes;
    else {
        mipTotals.count++;
        if (levels==chain) mipTotals.full+=bytes;
        else mipTotals.partial+=bytes;
        if (srgb) mipTotals.srgb+=bytes;
        if (usage & MTLTextureUsagePixelFormatView) mipTotals.views+=bytes;
        if (usage==MTLTextureUsageUnknown) mipTotals.unknown+=bytes;
        if (usage==MTLTextureUsageShaderRead && levels==chain && w*h>=1024u*1024u &&
            !(w&(w-1)) && !(h&(h-1))) mipTotals.strict+=bytes;
    }
    mipChanged=true;
    os_unfair_lock_unlock(&totalsLock);
    return levels>1;
}
enum FMUploadPath { FMCPUUpload, FMBufferBlit, FMGenerate };
static void observeMipCall(enum FMUploadPath route, NSUInteger level) {
    os_unfair_lock_lock(&totalsLock);
    if (route==FMGenerate) mipTotals.generated++;
    else if (route==FMCPUUpload) mipTotals.cpu[level!=0]++;
    else mipTotals.gpu[level!=0]++;
    mipChanged=true;
    os_unfair_lock_unlock(&totalsLock);
}
static bool snapshotMipTraffic(FMMipTotals *v) {
    os_unfair_lock_lock(&totalsLock);
    bool changed=mipChanged;
    if (changed) *v=mipTotals;
    mipChanged=false;
    os_unfair_lock_unlock(&totalsLock);
    return changed;
}
// Native mipmapped RGBA8/BGRA8, including sRGB, regardless of usage. Size
// buckets use per-slice area. Usage bits overlap. Length bins count allocation
// bytes once per array (allocatedSize already covers every slice).
typedef struct {
    uint64_t n, sizes[3], readOnly, unknown, view, write, target, calls[3];
} FMShape;
typedef struct {
    FMShape flat, array;
    uint64_t slices, longest, lengths[3], other;
} FMArrayTotals;
static FMArrayTotals arrayTotals;
static bool arraysChanged;
enum { FMFlatTag=1, FMArrayTag=2, FMMipTag=4 };

static unsigned observeNativeDescriptor(MTLTextureDescriptor *d, uint64_t bytes) {
    static atomic_uint reports,mobileTargets;
    if (d.textureType==MTLTextureType2D && d.width==d.height && d.width>=256 && d.width<2048 &&
        d.usage==5 && d.mipmapLevelCount>1 && (d.pixelFormat==70 || d.pixelFormat==71)) {
        if (atomic_fetch_add(&mobileTargets,1)<128)
            fprintf(stderr,"FM27 small target edge=%u levels=%u fmt=%u KiB=%llu\n",(unsigned)d.width,(unsigned)d.mipmapLevelCount,(unsigned)d.pixelFormat,(unsigned long long)(bytes/1024));
    }
    if(bytes>=12*1048576u && atomic_fetch_add(&reports,1)<150) {
        fprintf(stderr,"FM27 allocation MiB=%.2f w=%lu h=%lu levels=%lu count=%lu kind=%lu fmt=%lu usage=%lu storage=%lu samples=%lu\n",
            (double)bytes/1048576.0,(unsigned long)d.width,(unsigned long)d.height,
            (unsigned long)d.mipmapLevelCount,(unsigned long)d.arrayLength,
            (unsigned long)d.textureType,(unsigned long)d.pixelFormat,(unsigned long)d.usage,
            (unsigned long)d.storageMode,(unsigned long)d.sampleCount);
    }
    bool candidate=observeMipDescriptor(d,bytes);
    if (d.mipmapLevelCount<=1) return 0;
    MTLPixelFormat fmt=d.pixelFormat;
    MTLTextureType type=d.textureType;
    if ((fmt!=MTLPixelFormatRGBA8Unorm && fmt!=MTLPixelFormatBGRA8Unorm &&
         fmt!=MTLPixelFormatRGBA8Unorm_sRGB && fmt!=MTLPixelFormatBGRA8Unorm_sRGB) ||
        (type!=MTLTextureType2D && type!=MTLTextureType2DArray)) {
        os_unfair_lock_lock(&totalsLock);
        arrayTotals.other+=bytes;
        arraysChanged=true;
        os_unfair_lock_unlock(&totalsLock);
        return 0;
    }
    bool array=type==MTLTextureType2DArray;
    NSUInteger area=d.width*d.height, length=d.arrayLength;
    MTLTextureUsage usage=d.usage;
    os_unfair_lock_lock(&totalsLock);
    FMShape *v=array ? &arrayTotals.array : &arrayTotals.flat;
    v->n++;
    v->sizes[area<512u*512u ? 0 : area<1024u*1024u ? 1 : 2]+=bytes;
    if (usage==MTLTextureUsageShaderRead) v->readOnly+=bytes;
    if (usage==MTLTextureUsageUnknown) v->unknown+=bytes;
    if (usage & MTLTextureUsagePixelFormatView) v->view+=bytes;
    if (usage & MTLTextureUsageShaderWrite) v->write+=bytes;
    if (usage & MTLTextureUsageRenderTarget) v->target+=bytes;
    if (array) {
        arrayTotals.slices+=length;
        arrayTotals.longest=MAX(length,arrayTotals.longest);
        arrayTotals.lengths[length<=8 ? 0 : length<=32 ? 1 : 2]+=bytes;
    }
    arraysChanged=true;
    os_unfair_lock_unlock(&totalsLock);
    return (array ? FMArrayTag : FMFlatTag) | (candidate ? FMMipTag : 0);
}
// Native tags never enter the BC conversion path. Count only calls through
// the existing sliced replace, buffer blit and generateMipmaps selectors.
static unsigned observeTextureCall(unsigned tag, enum FMUploadPath route, NSUInteger level) {
    if (tag>=130 && tag<=135) return tag;
    if (!tag) return 0;
    if (tag & FMMipTag) observeMipCall(route,level);
    os_unfair_lock_lock(&totalsLock);
    FMShape *v=(tag & FMArrayTag) ? &arrayTotals.array : &arrayTotals.flat;
    v->calls[route]++;
    arraysChanged=true;
    os_unfair_lock_unlock(&totalsLock);
    return 0;
}
static bool snapshotArrays(FMArrayTotals *v) {
    os_unfair_lock_lock(&totalsLock);
    bool changed=arraysChanged;
    if (changed) *v=arrayTotals;
    arraysChanged=false;
    os_unfair_lock_unlock(&totalsLock);
    return changed;
}
void FMReportTextureAllocations(void) {
#ifndef FM_TEXTURE_POLICY_TEST
    extern void FMReportBufferAllocations(void);
    FMReportBufferAllocations();
#endif
    FMTextureTotals v;
    const double mib = 1048576.0;
    FMArrayTotals a;
    if (snapshotArrays(&a)) {
        FMShape f=a.flat,r=a.array;
        fprintf(stderr,"FM27 arrays cumulative mip8 MiB area(<512^2/512^2+/1024^2+) "
                "2D=%.1f/%.1f/%.1f array=%.1f/%.1f/%.1f otherMip=%.1f "
                "len(1-8/9-32/33+)=%.1f/%.1f/%.1f layers=%llu maxLen=%llu "
                "2D/array n=%llu/%llu readOnly=%.1f/%.1f unknown=%.1f/%.1f view=%.1f/%.1f "
                "write=%.1f/%.1f RT=%.1f/%.1f cpu=%llu/%llu blit=%llu/%llu gen=%llu/%llu\n",
                f.sizes[0]/mib,f.sizes[1]/mib,f.sizes[2]/mib,
                r.sizes[0]/mib,r.sizes[1]/mib,r.sizes[2]/mib,a.other/mib,
                a.lengths[0]/mib,a.lengths[1]/mib,a.lengths[2]/mib,a.slices,a.longest,
                f.n,r.n,f.readOnly/mib,r.readOnly/mib,f.unknown/mib,r.unknown/mib,
                f.view/mib,r.view/mib,f.write/mib,r.write/mib,f.target/mib,r.target/mib,
                f.calls[FMCPUUpload],r.calls[FMCPUUpload],f.calls[FMBufferBlit],
                r.calls[FMBufferBlit],f.calls[FMGenerate],r.calls[FMGenerate]);
    }
    FMMipTotals m;
    if (snapshotMipTraffic(&m))
        fprintf(stderr,"FM27 mip traffic cumulative n=%llu MiB single=%.1f full=%.1f partial=%.1f "
                "mipSRGB=%.1f viewFlag=%.1f unknown=%.1f strict=%.1f "
                "cpu0=%llu cpuOther=%llu blit0=%llu blitOther=%llu generated=%llu\n",
                (unsigned long long)m.count,m.single/mib,m.full/mib,m.partial/mib,
                m.srgb/mib,m.views/mib,m.unknown/mib,m.strict/mib,
                (unsigned long long)m.cpu[0],(unsigned long long)m.cpu[1],
                (unsigned long long)m.gpu[0],(unsigned long long)m.gpu[1],
                (unsigned long long)m.generated);
    if (!snapshotTextureTotals(&v)) return;
    fprintf(stderr,"FM27 TEX cumulative count=%llu blits=%llu MiB total=%.1f BC16=%.1f BC32=%.1f "
            "linear8=%.1f sRGB8=%.1f other=%.1f mipped=%.1f single=%.1f RT=%.1f staging=%.1f\n",
            (unsigned long long)v.textures, (unsigned long long)v.stages, v.total/mib,
            v.bc16/mib, v.bc32/mib, v.color8/mib, v.srgb8/mib, v.other/mib,
            v.mipped/mib, (v.total-v.mipped)/mib, v.targets/mib, v.staging/mib);
}

// One record owned by each observed 43-layer native texture. Each bit in a
// layer's mask represents a full CPU replace of that original mip level.
enum { FMCoverageTag=8, FMLayers=43 };
typedef struct {
    uint32_t masks[FMLayers], required, levels, width, height, serial;
    uint32_t cpu, partial, duplicates, blits, generated, distinct, done;
    uint64_t complete;
} FMArrayCoverage;
static atomic_uint coverageSerial;
static char coverageKey;
static void beginCoverage(id t, MTLTextureDescriptor *d, uint64_t bytes) {
    NSMutableData *data=[NSMutableData dataWithLength:sizeof(FMArrayCoverage)];
    FMArrayCoverage *c=data.mutableBytes;
    if (!c) return;
    c->width=(uint32_t)d.width;
    c->height=(uint32_t)d.height;
    c->levels=(uint32_t)d.mipmapLevelCount;
    c->required=(1u<<c->levels)-1;
    c->serial=atomic_fetch_add(&coverageSerial,1)+1;
    objc_setAssociatedObject(t,&coverageKey,data,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    fprintf(stderr,"FM27 coverage id=%u create=%ux%u layers=%d levels=%u format=%lu usage=%lu storage=%lu MiB=%.2f\n",
            c->serial,c->width,c->height,FMLayers,c->levels,(unsigned long)d.pixelFormat,
            (unsigned long)d.usage,(unsigned long)d.storageMode,bytes/1048576.0);
}
static void observeCoverage(id t, enum FMUploadPath route, NSUInteger level, NSUInteger slice,
                            MTLRegion r) {
    NSMutableData *data=objc_getAssociatedObject(t,&coverageKey);
    FMArrayCoverage *c=data.mutableBytes;
    if (!c) return;
    os_unfair_lock_lock(&totalsLock);
    uint32_t before=c->done, oldPartial=c->partial, oldDuplicates=c->duplicates;
    if (route==FMGenerate) c->generated++;
    else if (route==FMBufferBlit) c->blits++;
    else {
        c->cpu++;
        if (slice>=FMLayers || level>=c->levels || r.origin.x || r.origin.y || r.origin.z ||
            r.size.depth!=1 || r.size.width!=MAX(1u,c->width>>level) ||
            r.size.height!=MAX(1u,c->height>>level)) c->partial++;
        else if (c->masks[slice] & (1u<<level)) c->duplicates++;
        else {
            c->distinct++;
            c->masks[slice]|=1u<<level;
            if (c->masks[slice]==c->required) {
                c->done++;
                c->complete|=1ull<<slice;
            }
        }
    }
    uint32_t calls=c->cpu+c->blits+c->generated;
    bool report=!(calls&(calls-1)) || (before!=c->done && c->done==FMLayers) ||
        (!oldPartial && c->partial) || (!oldDuplicates && c->duplicates) ||
        (route==FMGenerate && c->generated==1) || (route==FMBufferBlit && c->blits==1);
    FMArrayCoverage v;
    if (report) v=*c;
    os_unfair_lock_unlock(&totalsLock);
    if (!report) return;
    uint32_t common=v.required,any=0;
    for (unsigned i=0;i<FMLayers;i++) {common&=v.masks[i]; any|=v.masks[i];}
    fprintf(stderr,"FM27 coverage id=%u cpu=%u full=%u/%u complete=%u/%d layerMask=%llx "
            "levelsAll=%x levelsAny=%x partial=%u repeat=%u blit=%u gen=%u\n",
            v.serial,v.cpu,v.distinct,v.levels*FMLayers,v.done,FMLayers,v.complete,
            common,any,v.partial,v.duplicates,v.blits,v.generated);
}

#ifndef FM_TEXTURE_POLICY_TEST
#include "FMTarget.h"
typedef id<MTLTexture> (*CreateTexture)(id,SEL,MTLTextureDescriptor *) __attribute__((ns_returns_retained));
typedef void (*UploadTexture)(id,SEL,MTLRegion,NSUInteger,NSUInteger,const void *,NSUInteger,NSUInteger);
typedef void (*UploadBuffer)(id,SEL,id<MTLBuffer>,NSUInteger,NSUInteger,NSUInteger,MTLSize,id<MTLTexture>,NSUInteger,NSUInteger,MTLOrigin);
static CreateTexture create;
static UploadTexture upload;
static UploadBuffer blit;
// Small tags describe native mip chains. Values 130–135 identify BC formats.
static char formatKey;
static void (*originalGenerate)(id,SEL,id<MTLTexture>);
static void observeGenerate(id encoder, SEL sel, id<MTLTexture> t) {
    NSNumber *tag=objc_getAssociatedObject(t,&formatKey);
    unsigned code=tag.unsignedIntValue;
    if (code & FMCoverageTag) observeCoverage(t,FMGenerate,0,0,(MTLRegion){0});
    observeTextureCall(code,FMGenerate,0);
    fmTargetGenerate(t);
    originalGenerate(encoder,sel,t);
}

static NSUInteger pixelBytes(id<MTLTexture> tex) {
    return (tex.pixelFormat == MTLPixelFormatA1BGR5Unorm ||
            tex.pixelFormat == MTLPixelFormatABGR4Unorm) ? 2 : 4;
}
static atomic_uint blits;
static id<MTLTexture> createMobileTexture(id self,SEL sel,MTLTextureDescriptor *desc) __attribute__((ns_returns_retained));
static id<MTLTexture> createMobileTexture(id self,SEL sel,MTLTextureDescriptor *desc) {
    unsigned fmt=(unsigned)desc.pixelFormat;
    if(fmt<130 || fmt>135) {
        id<MTLTexture> native = create(self,sel,desc);
        if (native) {
            fmTargetAttach(native,desc);
            uint64_t bytes=native.allocatedSize;
            recordTexture(bytes, native.pixelFormat, false, native.mipmapLevelCount, native.usage);
            unsigned tag=observeNativeDescriptor(desc,bytes);
            if (tag==FMArrayTag && desc.arrayLength==FMLayers && desc.mipmapLevelCount<32) {
                beginCoverage(native,desc,bytes);
                tag|=FMCoverageTag;
            }
            if (tag) objc_setAssociatedObject(native,&formatKey,@(tag),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return native;
    }
    MTLTextureDescriptor *replacement=[desc copy];
    const MTLPixelFormat full = (fmt & 1) ? MTLPixelFormatRGBA8Unorm_sRGB : MTLPixelFormatRGBA8Unorm;
    replacement.pixelFormat = canUsePackedPixels(desc,fmt) ?
        (fmt == 130 ? MTLPixelFormatA1BGR5Unorm : MTLPixelFormatABGR4Unorm) : full;
    id<MTLTexture> t = create(self,sel,replacement);
    if (!t && replacement.pixelFormat != full) {
        replacement.pixelFormat = full;
        t = create(self,sel,replacement);
    }
    if(t) {
        objc_setAssociatedObject(t,&formatKey,@(fmt),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        recordTexture(t.allocatedSize, t.pixelFormat, true, t.mipmapLevelCount, t.usage);
    }
    return t;
}
static bool fitRegion(id<MTLTexture> t, NSUInteger level, MTLOrigin o, MTLSize *s) {
    if(level>=t.mipmapLevelCount || level>=32 || s->depth!=1 || !s->width || !s->height) return false;
    NSUInteger w=MAX(1,t.width>>level),h=MAX(1,t.height>>level);
    if(o.x>=w || o.y>=h || w>16384 || h>16384) return false;
    s->width=MIN(w-o.x,s->width); s->height=MIN(h-o.y,s->height);
    return true;
}
static void uploadMobile(id t,SEL sel,MTLRegion r,NSUInteger level,NSUInteger slice,const void *bytes,NSUInteger stride,NSUInteger imageBytes) {
    fmTargetInput(t,level,true);
    NSNumber *tag=objc_getAssociatedObject(t,&formatKey);
    unsigned code=tag.unsignedIntValue;
    if (code & FMCoverageTag) observeCoverage(t,FMCPUUpload,level,slice,r);
    unsigned fmt=observeTextureCall(code,FMCPUUpload,level);
    if(!fmt) return upload(t,sel,r,level,slice,bytes,stride,imageBytes);
    if (!bytes || r.size.width > 16384) return;
    if (!stride) stride = ((r.size.width+3)/4) * (fmt<132 ? 8 : 16);
    if (!fitRegion(t,level,r.origin,&r.size)) return;
    const size_t width = r.size.width, height = r.size.height;
    const size_t blockRows = (height+3)/4, minRow = ((width+3)/4)*(fmt<132 ? 8 : 16);
    if (stride < minRow || stride > PTRDIFF_MAX ||
        blockRows-1 > (PTRDIFF_MAX-minRow)/stride) return;
    const size_t bpp = pixelBytes(t), row = width*bpp;
    // replaceRegion consumes the source synchronously. Each strip starts on
    // a BC block boundary, retaining the original (possibly padded) row pitch.
    const size_t strip = 64;
    void *pixels = malloc(row*MIN(strip,height));
    if (!pixels) { fprintf(stderr,"SHIM texture scratch allocation failed\n"); return; }
    for (size_t y=0; y<height; y+=strip) {
        MTLRegion part = r;
        part.origin.y += y;
        part.size.height = MIN(strip,height-y);
        const uint8_t *start = (const uint8_t *)bytes + (y/4)*stride;
        if (!bc_decode_pixels(fmt,start,stride,pixels,row,width,part.size.height,bpp)) {
            fprintf(stderr,"SHIM texture strip decode failed\n");
            break;
        }
        upload(t,sel,part,level,slice,pixels,row,row*part.size.height);
    }
    free(pixels);
}
static void blitMobile(id encoder,SEL sel,id<MTLBuffer> src,NSUInteger off,NSUInteger stride,NSUInteger img,MTLSize s,id<MTLTexture> t,NSUInteger slice,NSUInteger level,MTLOrigin o) {
    fmTargetInput(t,level,false);
    NSNumber *tag=objc_getAssociatedObject(t,&formatKey);
    unsigned code=tag.unsignedIntValue;
    if (code & FMCoverageTag) observeCoverage(t,FMBufferBlit,level,slice,((MTLRegion){o,s}));
    unsigned fmt=observeTextureCall(code,FMBufferBlit,level);
    if(!fmt) return blit(encoder,sel,src,off,stride,img,s,t,slice,level,o);
    if(s.width>16384) return;
    if(!stride) stride=((s.width+3)/4)*(fmt<132?8:16);
    if(!fitRegion(t,level,o,&s) || src.storageMode!=MTLStorageModeShared || !src.contents || off>src.length) {
        fprintf(stderr,"SHIM unsupported BC blit source\n"); return;
    }
    NSUInteger payload=((s.width+3)/4)*(fmt<132?8:16), rows=(s.height+3)/4;
    NSUInteger remaining=src.length-off;
    if(stride<payload || payload>remaining || (rows-1)>(remaining-payload)/stride) {
        fprintf(stderr,"SHIM invalid BC row data\n"); return;
    }
    // A scheduled GPU copy retains its own staging buffer until completion.
    const NSUInteger bpp=pixelBytes(t);
    NSUInteger row=(s.width*bpp+255)&~(NSUInteger)255;
    id<MTLBuffer> temp=[t.device newBufferWithLength:row*s.height options:MTLResourceStorageModeShared];
    if (temp) recordStaging(temp.allocatedSize);
    if(temp && bc_decode_pixels(fmt,(const uint8_t *)src.contents+off,stride,temp.contents,row,s.width,s.height,bpp)){
        blit(encoder,sel,temp,0,row,row*s.height,s,t,slice,level,o);
        if(atomic_fetch_add(&blits,1)<3) fprintf(stderr,"SHIM decoded BC buffer upload %lu x %lu\n",(unsigned long)s.width,(unsigned long)s.height);
    } else fprintf(stderr,"SHIM BC blit conversion failed\n");
}
// The previous storage conversion eliminated the separate managed copy.
// Keep normal Metal command ordering and completion. No extra CPU copy exists.
static void syncUnifiedResource(id encoder,SEL sel,id<MTLResource> resource) {
    static atomic_uint logged;
    if(atomic_fetch_add(&logged,1)<2) fprintf(stderr,"SHIM unified resource sync, mode %lu\n",(unsigned long)resource.storageMode);
}
static void syncUnifiedTexture(id encoder,SEL sel,id<MTLTexture> tex,NSUInteger slice,NSUInteger level) {
    syncUnifiedResource(encoder,sel,tex);
}
static void adaptSyncMethods(Class cls) {
    if(!cls) return;
    class_replaceMethod(cls,NSSelectorFromString(@"synchronizeResource:"),(IMP)syncUnifiedResource,"v@:@");
    class_replaceMethod(cls,NSSelectorFromString(@"synchronizeTexture:slice:level:"),(IMP)syncUnifiedTexture,"v@:@QQ");
}

__attribute__((constructor)) static void registerBC(void) {
    @autoreleasepool {
        id<MTLDevice> device=MTLCreateSystemDefaultDevice();
        if(!device) return;
        MTLTextureDescriptor *desc=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:4 height:4 mipmapped:NO];
        id<MTLTexture> t=[device newTextureWithDescriptor:desc];
        id<MTLCommandQueue> queue=[device newCommandQueue];
        id<MTLCommandBuffer> cb=[queue commandBuffer];
        id<MTLBlitCommandEncoder> enc=[cb blitCommandEncoder];
        Method m1=class_getInstanceMethod(object_getClass(device),@selector(newTextureWithDescriptor:));
        Method m2=class_getInstanceMethod(object_getClass(t),@selector(replaceRegion:mipmapLevel:slice:withBytes:bytesPerRow:bytesPerImage:));
        Method m3=class_getInstanceMethod(object_getClass(enc),@selector(copyFromBuffer:sourceOffset:sourceBytesPerRow:sourceBytesPerImage:sourceSize:toTexture:destinationSlice:destinationLevel:destinationOrigin:));
        adaptSyncMethods(object_getClass(enc));
        [enc endEncoding];
        if(device.supportsBCTextureCompression) return;
        if(m1 && m2 && m3) {
            fmTargetInstall(cb,enc);
            Method generate=class_getInstanceMethod(object_getClass(enc),@selector(generateMipmapsForTexture:));
            if (generate) originalGenerate=(void (*)(id,SEL,id<MTLTexture>))method_setImplementation(generate,(IMP)observeGenerate);
            upload=(UploadTexture)method_setImplementation(m2,(IMP)uploadMobile);
            blit=(UploadBuffer)method_setImplementation(m3,(IMP)blitMobile);
            create=(CreateTexture)method_setImplementation(m1,(IMP)createMobileTexture);
            fprintf(stderr,"SHIM BC adapter ready\n");
        }
    }
}

#endif // FM_TEXTURE_POLICY_TEST
