#pragma once
#include "Camera.hpp"
#include "Capture.hpp"
#include <vector>

namespace ocean {
class Renderer {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLLibrary> library;
    id<MTLComputePipelineState> waves, probe;
    id<MTLRenderPipelineState> sky, water;
    id<MTLDepthStencilState> noDepth, writeDepth;
    id<MTLBuffer> indices;
    id<MTLTexture> maps[2][2] = {};
    unsigned current = 0;
    bool first = true, cut = true;
    Frame previousInput = {};
    id<MTLBuffer> cameraHistory, uniforms, level;

    id<MTLFunction> function(NSString *name) {
        auto result = [library newFunctionWithName:name];
        require(result != nil, [@"Missing shader " stringByAppendingString:name]);
        return result;
    }

    id<MTLComputePipelineState> compute(NSString *name) {
        NSError *error = nil;
        auto pipeline = [device newComputePipelineStateWithFunction:function(name) error:&error];
        require(pipeline != nil, name, error);
        return pipeline;
    }

    id<MTLRenderPipelineState> graphics(NSString *name) {
        auto desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = function([name stringByAppendingString:@"VS"]);
        desc.fragmentFunction = function([name stringByAppendingString:@"FS"]);
        desc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        desc.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        NSError *error = nil;
        auto pipeline = [device newRenderPipelineStateWithDescriptor:desc error:&error];
        require(pipeline != nil, name, error);
        return pipeline;
    }

public:
    // Batch tracing calls these only after waiting for GPU completion.
    float surface() const { return *static_cast<const float *>(level.contents); }
    Frame renderedView() const { return *static_cast<const Frame *>(uniforms.contents); }
    void resetView() { cut = true; }
    void reset() { first = cut = true; }

    void setup(id<MTLDevice> gpu) {
        device = gpu;
        queue = [device newCommandQueue];
        require(queue != nil, @"Metal command queue unavailable");
        NSMutableString *source = [NSMutableString stringWithString:
            @"#include <metal_stdlib>\nusing namespace metal;\n"
            @"struct Frame { float4 eyeTime, rightTan, upAspect, forwardDt, sea, sun, grid; };\n"];
        NSError *error = nil;
        for (NSString *name in @[@"Waves", @"Ocean"]) {
            auto path = [NSBundle.mainBundle pathForResource:name ofType:@"metal"];
            require(path != nil, [@"Missing Metal resource " stringByAppendingString:name]);
            auto text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&error];
            require(text != nil, name, error);
            [source appendFormat:@"\n#line 1 \"%@.metal\"\n%@\n", name, text];
        }
        library = [device newLibraryWithSource:source options:nil error:&error];
        require(library != nil, @"Metal compilation failed", error);
        cameraHistory = [device newBufferWithLength:sizeof(float4) options:MTLResourceStorageModePrivate];
        require(cameraHistory != nil, @"Camera history allocation failed");
        waves = compute(@"waves");
        probe = compute(@"probe");
        sky = graphics(@"sky");
        water = graphics(@"ocean");
        auto depth = [MTLDepthStencilDescriptor new];
        depth.depthCompareFunction = MTLCompareFunctionAlways;
        depth.depthWriteEnabled = NO;
        noDepth = [device newDepthStencilStateWithDescriptor:depth];
        depth.depthCompareFunction = MTLCompareFunctionLessEqual;
        depth.depthWriteEnabled = YES;
        writeDepth = [device newDepthStencilStateWithDescriptor:depth];

        auto map = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                      width:512 height:512 mipmapped:YES];
        map.textureType = MTLTextureType2DArray;
        map.arrayLength = 3;
        map.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        map.storageMode = MTLStorageModePrivate;
        for (auto &pair : maps) for (auto &texture : pair) {
            texture = [device newTextureWithDescriptor:map];
            require(texture != nil, @"Wave map allocation failed");
        }
        std::vector<uint32_t> list;
        list.reserve(angles * rings * 6);
        for (unsigned j = 0; j < rings; ++j) {
            for (unsigned i = 0; i < angles; ++i) {
                const uint32_t a = j * (angles + 1) + i, b = a + angles + 1;
                list.insert(list.end(), {a, b, a + 1, a + 1, b, b + 1});
            }
        }
        indices = [device newBufferWithBytes:list.data() length:list.size() * sizeof(uint32_t)
                                    options:MTLResourceStorageModeShared];
        require(indices != nil, @"Index allocation failed");
        fprintf(stderr, "Metal %s\n", device.name.UTF8String);
    }

private:
    void updateWaves(id<MTLCommandBuffer> command, Frame frame, float cameraDt) {
        unsigned previous = current;
        current ^= 1;
        auto evolution = [command computeCommandEncoder];
        [evolution setComputePipelineState:waves];
        auto step = frame;
        if (first) { step.forwardDt.w = -1.f; first = false; }
        [evolution setBytes:&step length:sizeof(step) atIndex:0];
        for (unsigned i = 0; i < 2; ++i) {
            [evolution setTexture:maps[previous][i] atIndex:i];
            [evolution setTexture:maps[current][i] atIndex:i + 2];
        }
        [evolution dispatchThreads:MTLSizeMake(512,512,3) threadsPerThreadgroup:MTLSizeMake(8,8,1)];
        [evolution endEncoding];

        auto mips = [command blitCommandEncoder];
        for (auto texture : maps[current]) [mips generateMipmapsForTexture:texture];
        [mips endEncoding];

        // Metal tracks the write -> read dependency within this command buffer.
        // Fresh resources keep earlier in-flight draws from sharing uniforms.
        uniforms = [device newBufferWithBytes:&frame length:sizeof(frame) options:MTLResourceStorageModeShared];
        level = [device newBufferWithLength:sizeof(float) options:MTLResourceStorageModeShared];
        require(uniforms && level, @"View allocation failed");
        if (cut) { cameraDt = -1.f; cut = false; }
        auto fetch = [command computeCommandEncoder];
        [fetch setComputePipelineState:probe];
        [fetch setBuffer:uniforms offset:0 atIndex:0];
        [fetch setBuffer:level offset:0 atIndex:1];
        [fetch setBuffer:cameraHistory offset:0 atIndex:2];
        [fetch setBytes:&cameraDt length:sizeof(cameraDt) atIndex:3];
        [fetch setTexture:maps[current][0] atIndex:0];
        [fetch dispatchThreads:MTLSizeMake(1,1,1) threadsPerThreadgroup:MTLSizeMake(1,1,1)];
        [fetch endEncoding];
    }

public:
    // Build a short history before starting the playback clock. This settles
    // the vertical spring and carries foam trails into the first visible frame.
    void preroll(Frame start) {
        reset();
        auto command = [queue commandBuffer];
        constexpr float dt = 1.f / 30.f;
        for (int i = 89; i >= 0; --i) {
            auto step = start;
            step.eyeTime.w -= start.forwardDt.w + i * dt;
            step.forwardDt.w = dt;
            updateWaves(command, step, dt);
        }
        [command commit];
        [command waitUntilCompleted];
        require(command.status == MTLCommandBufferStatusCompleted, @"Cannot prepare waves", command.error);
    }

    id<MTLCommandBuffer> draw(Frame frame, float cameraDt, id<MTLTexture> target, id<MTLTexture> depth) {
        auto command = [queue commandBuffer];
        // While paused, a stationary camera can turn or change the light without
        // advancing the sea or the vertical spring. Keep the exact GPU eye height.
        bool still = !cut && frame.forwardDt.w == 0.f &&
            simd_all(frame.eyeTime == previousInput.eyeTime) &&
            frame.sea.x == previousInput.sea.x && frame.sea.y == previousInput.sea.y;
        if (still) {
            auto next = [device newBufferWithBytes:&frame length:sizeof(frame) options:MTLResourceStorageModeShared];
            require(next != nil, @"View allocation failed");
            auto copy = [command blitCommandEncoder];
            [copy copyFromBuffer:uniforms sourceOffset:sizeof(float) toBuffer:next
                 destinationOffset:sizeof(float) size:sizeof(float)];
            [copy endEncoding];
            uniforms = next;
        } else {
            updateWaves(command, frame, cameraDt);
        }
        previousInput = frame;
        [command addCompletedHandler:^(id<MTLCommandBuffer> completed) {
            require(completed.status == MTLCommandBufferStatusCompleted, @"Metal error", completed.error);
        }];

        auto pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = target;
        pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.depthAttachment.texture = depth;
        pass.depthAttachment.clearDepth = 1;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionDontCare;
        auto render = [command renderCommandEncoderWithDescriptor:pass];
        [render setCullMode:MTLCullModeNone];
        [render setVertexBuffer:uniforms offset:0 atIndex:0];
        [render setFragmentBuffer:uniforms offset:0 atIndex:0];
        for (unsigned i = 0; i < 2; ++i) {
            [render setVertexTexture:maps[current][i] atIndex:i];
            [render setFragmentTexture:maps[current][i] atIndex:i];
        }
        [render setRenderPipelineState:sky];
        [render setDepthStencilState:noDepth];
        [render drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [render setRenderPipelineState:water];
        [render setDepthStencilState:writeDepth];
        [render drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:indices.length / sizeof(uint32_t)
                           indexType:MTLIndexTypeUInt32 indexBuffer:indices indexBufferOffset:0];
        [render endEncoding];
        return command;
    }
};
}
