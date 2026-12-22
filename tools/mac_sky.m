// xcrun --sdk macosx clang -O2 -fobjc-arc -framework Foundation -framework Metal tools/mac_sky.m -o mac_sky
// mac_sky bc6h|bc1 1024|2048 < six-tightly-packed-faces > six-quarter-width-faces
// bc6h: unsigned BC6H to little-endian linear RGBA16Float (alpha 1).
// bc1: BC1_RGBA_sRGB to RGBA8 sRGB. Alpha is averaged linearly.
// bc3, bc3srgb: one single-layer BC3 surface to RGBA8, linear or sRGB.
// Face sequence and row direction are unchanged. No input or output headers.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdio.h>
#include <string.h>

static NSString *const source =
    @"#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "inline float4 average4(texture2d<float, access::sample> src, uint2 p) {\n"
    "    constexpr sampler point(coord::normalized, address::clamp_to_edge, filter::nearest);\n"
    "    float4 sum = 0.0f;\n"
    "    for (uint y=0; y<4; ++y) for (uint x=0; x<4; ++x) {\n"
    "        float2 uv=(float2(4u*p+uint2(x,y))+0.5f)/float(src.get_width());\n"
    "        sum+=src.sample(point,uv,level(0.0f));\n"
    "    }\n"
    "    return sum*(1.0f/16.0f);\n"
    "}\n"
    "kernel void hdr(texture2d<float, access::sample> src [[texture(0)]],\n"
    "                device half4 *dst [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {\n"
    "    float4 c=average4(src,p);\n"
    "    dst[p.y*(src.get_width()/4u)+p.x]=half4(half3(c.rgb),half(1.0f));\n"
    "}\n"
    "kernel void rgba(texture2d<float, access::sample> src [[texture(0)]],\n"
    "                 device uchar4 *dst [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {\n"
    "    float4 c=saturate(average4(src,p));\n"
    "    dst[p.y*(src.get_width()/4u)+p.x]=uchar4(round(saturate(c)*255.0f));\n"
    "}\n"
    "kernel void srgb(texture2d<float, access::sample> src [[texture(0)]],\n"
    "                 device uchar4 *dst [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {\n"
    "    float4 c=saturate(average4(src,p));\n"
    "    c.rgb=select(1.055f*pow(c.rgb,float3(1.0f/2.4f))-0.055f,12.92f*c.rgb,c.rgb<=0.0031308f);\n"
    "    dst[p.y*(src.get_width()/4u)+p.x]=uchar4(round(saturate(c)*255.0f));\n"
    "}\n";

static int fail(const char *reason, NSError *error) {
    fprintf(stderr,"mac_sky: %s%s%s\n",reason,error ? " - " : "",error ? error.localizedDescription.UTF8String : "");
    return 1;
}

static int run(BOOL hdr, NSUInteger edge, BOOL bc3, BOOL linear) {
    const NSUInteger count=bc3 ? 1 : 6;
    const NSUInteger out=edge/4;
    const NSUInteger row=out*((hdr||bc3) ? 16 : 8);
    const NSUInteger inputFace=row*out, outputFace=out*out*(hdr ? 8 : 4);
    NSMutableData *input=[NSMutableData dataWithLength:count*inputFace];
    if (!input || fread(input.mutableBytes,1,input.length,stdin)!=input.length ||
        fgetc(stdin)!=EOF || ferror(stdin))
        return fail("incorrect surface count or length",nil);

    id<MTLDevice> gpu=MTLCreateSystemDefaultDevice();
    if (!gpu || ![gpu supportsFamily:MTLGPUFamilyApple1] || !gpu.supportsBCTextureCompression)
        return fail("Apple silicon with Metal BC texture support required",nil);
    NSError *error=nil;
    id<MTLLibrary> library=[gpu newLibraryWithSource:source options:nil error:&error];
    if (!library) return fail("could not compile Metal filter",error);
    id<MTLFunction> kernel=[library newFunctionWithName:hdr ? @"hdr" : (linear ? @"rgba" : @"srgb")];
    if (!kernel) return fail("missing Metal kernel",nil);
    id<MTLComputePipelineState> pipeline=[gpu newComputePipelineStateWithFunction:kernel error:&error];
    if (!pipeline) return fail("could not build Metal pipeline",error);

    MTLPixelFormat fmt=hdr ? MTLPixelFormatBC6H_RGBUfloat : MTLPixelFormatBC1_RGBA_sRGB;
    if (bc3) fmt=linear ? MTLPixelFormatBC3_RGBA : MTLPixelFormatBC3_RGBA_sRGB;
    MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:fmt
                                                        width:edge height:edge mipmapped:NO];
    d.storageMode=MTLStorageModeShared;
    d.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> face=[gpu newTextureWithDescriptor:d];
    id<MTLBuffer> output=[gpu newBufferWithLength:count*outputFace options:MTLResourceStorageModeShared];
    id<MTLCommandQueue> queue=[gpu newCommandQueue];
    if (!face || !output.contents || !queue) return fail("Metal allocation failed",nil);
    // Reuse one texture. The CPU only replaces it after the GPU has finished.
    // Keep stdout empty until every face has succeeded.
    for (NSUInteger i=0;i<count;i++) {
        @autoreleasepool {
            [face replaceRegion:MTLRegionMake2D(0,0,edge,edge) mipmapLevel:0
                      withBytes:(const uint8_t *)input.bytes+i*inputFace bytesPerRow:row];
            id<MTLCommandBuffer> cb=[queue commandBuffer];
            id<MTLComputeCommandEncoder> enc=[cb computeCommandEncoder];
            if (!enc) return fail("could not create compute encoder",nil);
            [enc setComputePipelineState:pipeline];
            [enc setTexture:face atIndex:0];
            [enc setBuffer:output offset:i*outputFace atIndex:0];
            [enc dispatchThreads:MTLSizeMake(out,out,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            if (cb.status!=MTLCommandBufferStatusCompleted)
                return fail("GPU filtering failed",cb.error);
        }
    }
    if (fwrite(output.contents,1,count*outputFace,stdout)!=count*outputFace || fflush(stdout)!=0)
        return fail("stdout write failed",nil);
    return 0;
}
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc!=3 || (strcmp(argv[1],"bc6h") && strcmp(argv[1],"bc1") && strcmp(argv[1],"bc3") && strcmp(argv[1],"bc3srgb")) ||
            (strcmp(argv[2],"1024") && strcmp(argv[2],"2048")))
            return fail("usage: mac_sky bc6h|bc1|bc3|bc3srgb 1024|2048",nil);
        return run(!strcmp(argv[1],"bc6h"),!strcmp(argv[2],"1024") ? 1024 : 2048, !strncmp(argv[1],"bc3",3), !strcmp(argv[1],"bc3"));
    }
}
