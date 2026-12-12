#pragma once
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#include <cstdio>
#include <cstdlib>

namespace ocean {
inline void require(bool ok, NSString *message, NSError *error = nil) {
    if (ok) return;
    fprintf(stderr, "%s %s\n", message.UTF8String, error ? error.localizedDescription.UTF8String : "");
    std::exit(1);
}

// A failed screenshot or recording must not close the interactive app.
struct CaptureFailure { NSString *detail; };
inline void checkCapture(bool ok, NSString *message, NSError *error = nil) {
    if (!ok) throw CaptureFailure{error ? error.localizedDescription : message};
}

// Capture from the same render pass as the live window, before Cocoa controls.
class Capture {
    id<MTLBuffer> pixels;
    NSUInteger stride = 0, w = 0, h = 0;
    AVAssetWriter *writer = nil;
    AVAssetWriterInput *input;
    AVAssetWriterInputPixelBufferAdaptor *adaptor;
    CMTime previous = kCMTimeInvalid;

public:
    bool recording() const { return writer != nil; }
    bool resized(id<MTLTexture> image) const { return w != image.width || h != image.height; }
    void copy(id<MTLCommandBuffer> cmd, id<MTLTexture> image) {
        if (!pixels || resized(image)) {
            w = image.width;
            h = image.height;
            stride = (w * 4 + 255) & ~NSUInteger(255);
            pixels = [image.device newBufferWithLength:stride * h options:MTLResourceStorageModeShared];
            checkCapture(pixels != nil, @"Capture allocation failed");
        }
        auto blit = [cmd blitCommandEncoder];
        [blit copyFromTexture:image sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0,0,0)
                   sourceSize:MTLSizeMake(w,h,1) toBuffer:pixels destinationOffset:0
       destinationBytesPerRow:stride destinationBytesPerImage:stride * h];
        [blit endEncoding];
    }

    void png(NSString *path) {
        NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc]
            initWithBitmapDataPlanes:nullptr pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4
            hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace
            bitmapFormat:NSBitmapFormatAlphaNonpremultiplied
            bytesPerRow:stride bitsPerPixel:32];
        checkCapture(bitmap != nil, @"Bitmap allocation failed");
        // NSBitmapImageRep PNG encoding expects explicit RGBA byte order.
        for (NSUInteger y = 0; y < h; ++y) {
            auto src = static_cast<const uint8_t *>(pixels.contents) + stride * y;
            auto dst = bitmap.bitmapData + stride * y;
            for (NSUInteger x = 0; x < w; ++x, src += 4, dst += 4) {
                dst[0] = src[2]; dst[1] = src[1]; dst[2] = src[0]; dst[3] = 255;
            }
        }
        NSData *data = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        NSError *error = nil;
        BOOL saved = [data writeToFile:path options:NSDataWritingWithoutOverwriting error:&error];
        checkCapture(saved, @"PNG を保存できませんでした", error);
        fprintf(stderr, "PNG %s\n", path.fileSystemRepresentation);
    }

    void start(NSString *path, bool realtime, int takeFps = 0) {
        checkCapture(!(w % 2 || h % 2), @"Use an even pixel width and height for H.264");
        NSError *error = nil;
        writer = [[AVAssetWriter alloc] initWithURL:[NSURL fileURLWithPath:path] fileType:AVFileTypeMPEG4 error:&error];
        checkCapture(writer != nil, @"Cannot create recording", error);
        writer.shouldOptimizeForNetworkUse = YES;
        NSMutableDictionary *compression = [@{ AVVideoAverageBitRateKey:@(w * h * 11) } mutableCopy];
        if (takeFps) {
            // Preserve the moving detail of the foam in high resolution exports.
            compression[AVVideoAverageBitRateKey] = @(w * h * 17);
            compression[AVVideoExpectedSourceFrameRateKey] = @(takeFps);
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel;
        }
        NSMutableDictionary *settings = [@{
            AVVideoCodecKey:AVVideoCodecTypeH264, AVVideoWidthKey:@(w), AVVideoHeightKey:@(h),
            AVVideoCompressionPropertiesKey:compression
        } mutableCopy];
        if (takeFps) {
            settings[AVVideoColorPropertiesKey] = @{
                AVVideoColorPrimariesKey:AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey:AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey:AVVideoYCbCrMatrix_ITU_R_709_2
            };
        }
        input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:settings];
        input.expectsMediaDataInRealTime = realtime;
        adaptor = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input
            sourcePixelBufferAttributes:@{ (id)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_32BGRA),
                                           (id)kCVPixelBufferWidthKey:@(w), (id)kCVPixelBufferHeightKey:@(h) }];
        checkCapture([writer canAddInput:input], @"Cannot encode these dimensions");
        [writer addInput:input];
        bool started = [writer startWriting];
        checkCapture(started, @"Recording failed to start", writer.error);
        [writer startSessionAtSourceTime:kCMTimeZero];
        previous = kCMTimeInvalid;
        fprintf(stderr, "MP4 %s\n", path.fileSystemRepresentation);
    }

    void append(CMTime pts) {
        if (CMTIME_IS_VALID(previous) && CMTimeCompare(pts, previous) <= 0) return;
        for (int i = 0; !input.readyForMoreMediaData; ++i) {
            checkCapture(i < 5000 && writer.status == AVAssetWriterStatusWriting, @"Encoder unavailable", writer.error);
            [NSThread sleepForTimeInterval:.001];
        }
        CVPixelBufferRef frame = nullptr;
        checkCapture(adaptor.pixelBufferPool && CVPixelBufferPoolCreatePixelBuffer(nullptr, adaptor.pixelBufferPool, &frame)
                == kCVReturnSuccess, @"Pixel buffer allocation failed");
        if (CVPixelBufferLockBaseAddress(frame, 0) != kCVReturnSuccess) {
            CVPixelBufferRelease(frame);
            throw CaptureFailure{@"録画用の画像を準備できませんでした"};
        }
        auto destination = static_cast<unsigned char *>(CVPixelBufferGetBaseAddress(frame));
        for (NSUInteger y = 0; y < h; ++y)
            memcpy(destination + CVPixelBufferGetBytesPerRow(frame) * y,
                   static_cast<unsigned char *>(pixels.contents) + stride * y, w * 4);
        CVPixelBufferUnlockBaseAddress(frame, 0);
        const bool sent = [adaptor appendPixelBuffer:frame withPresentationTime:pts];
        CVPixelBufferRelease(frame);
        checkCapture(sent, @"Encoder rejected a frame", writer.error);
        previous = pts;
    }

    void finish(CMTime end = kCMTimeInvalid) {
        if (!writer) return;
        checkCapture(writer.status == AVAssetWriterStatusWriting, @"録画を終了できませんでした", writer.error);
        if (CMTIME_IS_VALID(end)) [writer endSessionAtSourceTime:end];
        [input markAsFinished];
        auto done = dispatch_semaphore_create(0);
        [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        checkCapture(writer.status == AVAssetWriterStatusCompleted, @"MP4 save failed", writer.error);
        releaseWriter();
    }

    void releaseWriter() {
        writer = nil;
        input = nil;
        adaptor = nil;
    }
};
}
