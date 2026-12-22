// xcrun --sdk macosx clang -O2 -fobjc-arc -framework Foundation -framework Metal tools/mac_backdrop.m -o mac_backdrop
// Input is one tightly packed 16:9 BC1 sRGB image. Output is 1280 x 720
// straight-alpha RGBA8 sRGB in the same row order. Neither stream has a header.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdio.h>
#include <string.h>

enum { outputWidth=1280, outputHeight=720 };

static NSString *const filterSource =
    @"#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "kernel void backdrop(texture2d<float,access::sample> src [[texture(0)]],\n"
    "                     device uchar4 *dst [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {\n"
    "    constexpr sampler nearest(coord::normalized, address::clamp_to_edge, filter::nearest);\n"
    // Both box sizes are exact in units of 1/5 source pixel. The endpoints
    // are integers even at 4096 -> 1280, which needs fractional edge weights.
    "    const uint step5 = src.get_width() == 3840u ? 15u : 16u;\n"
    "    const uint2 lo=p*step5, hi=lo+step5;\n"
    "    const float2 size=float2(src.get_width(),src.get_height());\n"
    "    float4 sum=0.0f;\n"
    "    for (uint y=lo.y/5u; y*5u<hi.y; ++y) {\n"
    "        uint dy=min(hi.y,5u*y+5u)-max(lo.y,5u*y);\n"
    "        for (uint x=lo.x/5u; x*5u<hi.x; ++x) {\n"
    "            uint dx=min(hi.x,5u*x+5u)-max(lo.x,5u*x);\n"
    "            float2 uv=(float2(x,y)+0.5f)/size;\n"
    // The Metal BC1 sRGB sampler returns linear RGB. Filter premultiplied
    // colors to keep transparent block texels from darkening an edge.
    "            float4 c=src.sample(nearest,uv,level(0.0f));\n"
    "            sum+=float4(c.rgb*c.a,c.a)*float(dx*dy);\n"
    "        }\n"
    "    }\n"
    "    float3 rgb=sum.a>0.0f ? saturate(sum.rgb/sum.a) : float3(0.0f);\n"
    "    rgb=select(1.055f*pow(rgb,float3(1.0f/2.4f))-0.055f,12.92f*rgb,rgb<=0.0031308f);\n"
    "    float alpha=sum.a/float(step5*step5);\n"
    "    dst[1280u*p.y+p.x]=uchar4(round(saturate(float4(rgb,alpha))*255.0f));\n"
    "}\n";

static int fail(const char *reason, NSError *error) {
    fprintf(stderr,"mac_backdrop: %s%s%s\n",reason,error ? " - " : "",
            error ? error.localizedDescription.UTF8String : "");
    return 1;
}

static int run(NSUInteger width) {
    const NSUInteger height=width*9/16;
    const NSUInteger row=width/4*8, bytes=row*(height/4);
    const NSUInteger outBytes=outputWidth*outputHeight*4;
    NSMutableData *input=[NSMutableData dataWithLength:bytes];
    if (!input || fread(input.mutableBytes,1,bytes,stdin)!=bytes ||
        fgetc(stdin)!=EOF || ferror(stdin))
        return fail("expected exactly one 16:9 BC1 surface",nil);

    id<MTLDevice> gpu=MTLCreateSystemDefaultDevice();
    if (!gpu || ![gpu supportsFamily:MTLGPUFamilyApple1] || !gpu.supportsBCTextureCompression)
        return fail("Apple silicon with Metal BC texture support required",nil);
    NSError *error=nil;
    id<MTLLibrary> lib=[gpu newLibraryWithSource:filterSource options:nil error:&error];
    if (!lib) return fail("could not compile Metal filter",error);
    id<MTLFunction> kernel=[lib newFunctionWithName:@"backdrop"];
    if (!kernel) return fail("missing Metal kernel",nil);
    id<MTLComputePipelineState> pipeline=[gpu newComputePipelineStateWithFunction:kernel error:&error];
    if (!pipeline) return fail("could not build Metal pipeline",error);

    MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBC1_RGBA_sRGB
                                                        width:width height:height mipmapped:NO];
    d.storageMode=MTLStorageModeShared;
    d.usage=MTLTextureUsageShaderRead;
    id<MTLTexture> image=[gpu newTextureWithDescriptor:d];
    id<MTLBuffer> output=[gpu newBufferWithLength:outBytes options:MTLResourceStorageModeShared];
    id<MTLCommandQueue> queue=[gpu newCommandQueue];
    if (!image || !output.contents || !queue) return fail("Metal allocation failed",nil);
    [image replaceRegion:MTLRegionMake2D(0,0,width,height) mipmapLevel:0
               withBytes:input.bytes bytesPerRow:row];
    id<MTLCommandBuffer> cb=[queue commandBuffer];
    id<MTLComputeCommandEncoder> enc=[cb computeCommandEncoder];
    if (!enc) return fail("could not create compute encoder",nil);
    [enc setComputePipelineState:pipeline];
    [enc setTexture:image atIndex:0];
    [enc setBuffer:output offset:0 atIndex:0];
    [enc dispatchThreads:MTLSizeMake(outputWidth,outputHeight,1) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
    [enc endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    if (cb.status!=MTLCommandBufferStatusCompleted) return fail("GPU filtering failed",cb.error);
    if (fwrite(output.contents,1,outBytes,stdout)!=outBytes || fflush(stdout)!=0)
        return fail("stdout write failed",nil);
    return 0;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc!=2 || (strcmp(argv[1],"3840") && strcmp(argv[1],"4096")))
            return fail("usage: mac_backdrop 3840|4096",nil);
        return run(!strcmp(argv[1],"3840") ? 3840 : 4096);
    }
}
