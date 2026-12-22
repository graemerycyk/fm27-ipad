// Check the actual GPU interpretation of the packed words, independently of
// the CPU test. All texels are generated here. A device build is unnecessary.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <math.h>
#include <stdio.h>
// Use the production policy and counters without installing any device hooks.
#define FM_TEXTURE_POLICY_TEST
#include "../shim/overrides/AppKit_Textures.m"
#include <assert.h>

static void testPolicy(void) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:
        MTLPixelFormatRGBA8Unorm width:512 height:512 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    assert(canUsePackedPixels(d,130));
    d.width=1024; d.height=256;
    assert(canUsePackedPixels(d,132));
    d.width=128; d.height=2048;
    assert(canUsePackedPixels(d,134));
    for (unsigned fmt=131;fmt<=135;fmt+=2) assert(!canUsePackedPixels(d,fmt));
    assert(!canUsePackedPixels(d,136));
    d.height=2047; assert(!canUsePackedPixels(d,130));
    d.width=127; d.height=4096; assert(!canUsePackedPixels(d,130));
    d.width=2048; d.height=128;
    d.usage = MTLTextureUsageUnknown; assert(canUsePackedPixels(d,130));
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    assert(!canUsePackedPixels(d,130));
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    assert(!canUsePackedPixels(d,130));
    d.usage = MTLTextureUsageShaderWrite; assert(!canUsePackedPixels(d,130));
    d.usage = MTLTextureUsageShaderRead;
    d.sampleCount=4; assert(!canUsePackedPixels(d,130));
    d.sampleCount=1; d.arrayLength=2; assert(!canUsePackedPixels(d,130));
    d.arrayLength=1; d.textureType=MTLTextureType2DArray; assert(!canUsePackedPixels(d,130));

    FMMipTotals m;
    assert(!snapshotMipTraffic(&m));
    d.textureType=MTLTextureType2D;
    d.width=1024; d.height=1024; d.mipmapLevelCount=1;
    assert(!observeMipDescriptor(d,1));
    d.mipmapLevelCount=11;
    assert(observeMipDescriptor(d,2));
    d.pixelFormat=MTLPixelFormatBGRA8Unorm_sRGB;
    d.usage=MTLTextureUsageShaderRead|MTLTextureUsagePixelFormatView;
    assert(observeMipDescriptor(d,4));
    d.usage=MTLTextureUsageUnknown; d.mipmapLevelCount=5;
    assert(observeMipDescriptor(d,8));
    d.usage=MTLTextureUsageShaderRead|MTLTextureUsageRenderTarget;
    assert(!observeMipDescriptor(d,16));
    d.usage=MTLTextureUsageShaderRead; d.width=128;
    assert(!observeMipDescriptor(d,32));
    d.width=1024; d.pixelFormat=MTLPixelFormatR8Unorm;
    assert(!observeMipDescriptor(d,64));
    assert(snapshotMipTraffic(&m) && m.count==3 && m.single==1 && m.full==6 && m.partial==8);
    assert(m.strict==2 && m.views==4 && m.unknown==8 && m.srgb==12);
    assert(!snapshotMipTraffic(&m));
    observeMipCall(FMCPUUpload,0); observeMipCall(FMBufferBlit,3); observeMipCall(FMGenerate,0);
    assert(snapshotMipTraffic(&m) && m.cpu[0]==1 && !m.cpu[1] && !m.gpu[0] && m.gpu[1]==1);
    assert(m.generated==1 && !snapshotMipTraffic(&m));

    FMArrayTotals a;
    assert(!snapshotArrays(&a));
    for (unsigned fmt=130;fmt<=135;fmt++)
        assert(observeTextureCall(fmt,FMCPUUpload,0)==fmt);
    assert(!observeTextureCall(0,FMBufferBlit,0));
    d.mipmapLevelCount=1;
    assert(!observeNativeDescriptor(d,64) && !snapshotArrays(&a));
    d.mipmapLevelCount=5;
    assert(!observeNativeDescriptor(d,64));
    d.pixelFormat=MTLPixelFormatRGBA8Unorm_sRGB;
    unsigned flat=observeNativeDescriptor(d,32);
    assert(flat==(FMFlatTag|FMMipTag));
    d.width=d.height=512;
    d.usage=MTLTextureUsageShaderWrite|MTLTextureUsageRenderTarget;
    assert(observeNativeDescriptor(d,16)==FMFlatTag);
    d.textureType=MTLTextureType2DArray;
    d.arrayLength=8; d.usage=MTLTextureUsageShaderRead|MTLTextureUsagePixelFormatView;
    unsigned array=observeNativeDescriptor(d,8);
    assert(array==FMArrayTag);
    d.width=d.height=256; d.arrayLength=32; d.usage=MTLTextureUsageUnknown;
    assert(observeNativeDescriptor(d,4)==FMArrayTag);
    d.width=d.height=1024; d.arrayLength=33; d.usage=MTLTextureUsageShaderRead;
    assert(observeNativeDescriptor(d,2)==FMArrayTag);
    assert(snapshotArrays(&a) && a.other==64 && a.flat.n==2 && a.array.n==3);
    assert(a.slices==73 && a.longest==33 && a.lengths[0]==8 && a.lengths[1]==4 && a.lengths[2]==2);
    assert(a.array.sizes[0]==4 && a.array.sizes[1]==8 && a.array.sizes[2]==2);
    assert(a.flat.sizes[1]==16 && a.flat.sizes[2]==32 && a.flat.target==16 && a.flat.write==16);
    assert(a.flat.readOnly==32 && a.array.readOnly==2 && a.array.view==8 && a.array.unknown==4);
    assert(!snapshotArrays(&a));
    assert(!observeTextureCall(flat,FMCPUUpload,1));
    assert(!observeTextureCall(array,FMBufferBlit,0));
    assert(!observeTextureCall(array,FMGenerate,0));
    assert(snapshotArrays(&a) && a.flat.calls[FMCPUUpload]==1 && !a.array.calls[FMCPUUpload]);
    assert(a.array.calls[FMBufferBlit]==1 && a.array.calls[FMGenerate]==1 && !snapshotArrays(&a));
    assert(snapshotMipTraffic(&m) && m.count==4 && m.cpu[1]==1 && !m.gpu[0] && m.generated==1);

    NSObject *sample=[NSObject new];
    d.arrayLength=FMLayers; d.width=1024; d.height=512; d.mipmapLevelCount=11;
    beginCoverage(sample,d,0);
    NSMutableData *data=objc_getAssociatedObject(sample,&coverageKey);
    FMArrayCoverage *c=data.mutableBytes;
    assert(c && c->required==2047 && c->done==0);
    assert(!observeTextureCall(FMArrayTag|FMCoverageTag,FMCPUUpload,0));
    for (unsigned fmt=130;fmt<=135;fmt++) assert(!(fmt & FMCoverageTag));
    for (unsigned level=0;level<11;level++)
        for (unsigned layer=0;layer<FMLayers;layer++) {
            MTLRegion region=MTLRegionMake2D(0,0,1024u>>level,MAX(1u,512u>>level));
            observeCoverage(sample,FMCPUUpload,level,layer,region);
        }
    assert(c->distinct==473 && c->done==43 && c->complete==(1ull<<43)-1);
    observeCoverage(sample,FMCPUUpload,0,42,MTLRegionMake2D(0,0,1024,512));
    observeCoverage(sample,FMCPUUpload,0,1,MTLRegionMake2D(0,1,1024,511));
    observeCoverage(sample,FMCPUUpload,32,43,(MTLRegion){0});
    observeCoverage(sample,FMBufferBlit,0,1,(MTLRegion){0});
    observeCoverage(sample,FMGenerate,0,0,(MTLRegion){0});
    assert(c->distinct==473 && c->duplicates==1 && c->partial==2 && c->blits==1 && c->generated==1);

    FMTextureTotals v;
    assert(!snapshotTextureTotals(&v));
    recordTexture(1,MTLPixelFormatA1BGR5Unorm,true,2,MTLTextureUsageShaderRead);
    recordTexture(2,MTLPixelFormatRGBA8Unorm_sRGB,true,1,MTLTextureUsageShaderRead);
    recordTexture(4,MTLPixelFormatBGRA8Unorm,false,1,MTLTextureUsageRenderTarget);
    recordTexture(8,MTLPixelFormatRGBA8Unorm_sRGB,false,3,MTLTextureUsageShaderRead);
    recordTexture(16,MTLPixelFormatR8Unorm,false,1,MTLTextureUsageShaderRead);
    assert(snapshotTextureTotals(&v) && v.total==31 && v.textures==5);
    assert(v.bc16==1 && v.bc32==2 && v.color8==4 && v.srgb8==8 && v.other==16);
    assert(v.mipped==9 && v.targets==4 && !v.staging);
    assert(!snapshotTextureTotals(&v));
    recordStaging(32);
    assert(snapshotTextureTotals(&v) && v.stages==1 && v.staging==32 && v.total==31);
    assert(!snapshotTextureTotals(&v));
}

static BOOL checkTexture(id<MTLDevice> device, id<MTLComputePipelineState> pipeline,
                         unsigned bc, MTLPixelFormat format) {
    // Red, green, blue and transparent black. Endpoints select colour zero.
    const uint16_t primaries[] = {0xf800, 0x07e0, 0x001f};
    uint8_t input[64] = {0};
    const size_t blockSize = bc == 130 ? 8 : 16;
    for (unsigned i = 0; i < 3; i++) {
        uint8_t *block = input + i * blockSize;
        if (bc == 132) block[0] = block[1] = 0xff;
        if (bc == 134) block[0] = 255;
        block[blockSize-8] = (uint8_t)primaries[i];
        block[blockSize-7] = (uint8_t)(primaries[i] >> 8);
    }
    if (bc == 130) input[3 * blockSize + 4] = 0xff;
    uint16_t packed[16];
    if (!bc_decode_pixels(bc, input, 0, packed, sizeof(packed), 16, 1, 2)) return NO;

    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
        width:16 height:1 mipmapped:NO];
    desc.storageMode = MTLStorageModeShared;
    id<MTLTexture> tex = [device newTextureWithDescriptor:desc];
    id<MTLBuffer> out = [device newBufferWithLength:16 * 4 * sizeof(float)
                                             options:MTLResourceStorageModeShared];
    if (!tex || !out) return NO;
    [tex replaceRegion:MTLRegionMake2D(0, 0, 16, 1) mipmapLevel:0
             withBytes:packed bytesPerRow:sizeof(packed)];
    id<MTLCommandQueue> queue = [device newCommandQueue];
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    id<MTLComputeCommandEncoder> enc = [commands computeCommandEncoder];
    [enc setComputePipelineState:pipeline];
    [enc setTexture:tex atIndex:0];
    [enc setBuffer:out offset:0 atIndex:0];
    [enc dispatchThreads:MTLSizeMake(16, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    [enc endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    if (commands.status != MTLCommandBufferStatusCompleted) return NO;
    const float *rgba = out.contents;
    for (unsigned i = 0; i < 16; ++i) {
        for (unsigned c = 0; c < 4; ++c) {
            float expected = i < 12 && (c == 3 || c == i/4) ? 1.f : 0.f;
            if (!(fabsf(rgba[i*4+c] - expected) < 0.005f)) return NO;
        }
    }
    return YES;
}

int main(void) {
    @autoreleasepool {
        testPolicy();
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            fprintf(stderr, "Metal device unavailable. Run on an Apple silicon Mac.\n");
            return 1;
        }
        NSString *source = @"#include <metal_stdlib>\n"
            "using namespace metal;\n"
            "kernel void readPixels(texture2d<float, access::read> tex [[texture(0)]], "
            "device float4 *out [[buffer(0)]], uint x [[thread_position_in_grid]]) "
            "{ out[x] = tex.read(uint2(x, 0)); }";
        NSError *error = nil;
        id<MTLLibrary> lib = [device newLibraryWithSource:source options:nil error:&error];
        if (!lib) return 1;
        id<MTLComputePipelineState> pipeline = [device
            newComputePipelineStateWithFunction:[lib newFunctionWithName:@"readPixels"] error:&error];
        if (!pipeline || !checkTexture(device, pipeline, 130, MTLPixelFormatA1BGR5Unorm) ||
            !checkTexture(device, pipeline, 132, MTLPixelFormatABGR4Unorm) ||
            !checkTexture(device, pipeline, 134, MTLPixelFormatABGR4Unorm)) {
            fprintf(stderr, "Packed Metal texture check failed.\n");
            return 1;
        }
        puts("Metal texture readback passed for primary colours and transparency.");
        return 0;
    }
}
