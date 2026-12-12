#import <MetalKit/MetalKit.h>
#include "Renderer.hpp"
#include "Take21.hpp"
#include <fstream>
#include <map>
#include <sstream>
#include <string>

using namespace ocean;

static constexpr int takeWidth = 3024, takeHeight = 1898;

static NSString *capturePath(NSString *type) {
    auto formatter = [NSDateFormatter new];
    formatter.dateFormat = @"yyyyMMdd-HHmmss-SSS";
    auto files = NSFileManager.defaultManager;
    NSError *error = nil;
    auto pictures = [files URLForDirectory:NSPicturesDirectory inDomain:NSUserDomainMask
                         appropriateForURL:nil create:NO error:&error];
    checkCapture(pictures != nil, @"ピクチャフォルダを取得できませんでした", error);
    auto directory = [pictures.path stringByAppendingPathComponent:@"Ocean"];
    auto made = [files createDirectoryAtPath:directory withIntermediateDirectories:YES
                                  attributes:nil error:&error];
    checkCapture(made, directory, error);
    return [directory stringByAppendingPathComponent:
        [NSString stringWithFormat:@"Ocean-%@.%@", [formatter stringFromDate:NSDate.date], type]];
}

@interface OceanView : MTKView <MTKViewDelegate> {
@public
    Camera camera;
    Take21 take;
    Renderer renderer;
    Capture capture;
@private
    NSPoint anchor;
    NSTextField *hint;
    NSView *panel;
    NSString *notice, *recordPath;
    double noticeUntil;
    bool help, showFPS, snapshot, record;
    double lastTick, showUntil, fpsStart, recordEpoch, fps;
    unsigned count;
}
- (void)configure:(BOOL)interactive;
- (void)startTake:(id)sender;
- (void)toggleHelp:(id)sender;
- (void)finishRecording;
@end

@implementation OceanView
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (void)configure:(BOOL)interactive {
    self.paused = YES;
    self.framebufferOnly = NO;
    self.colorPixelFormat = MTLPixelFormatBGRA8Unorm;
    self.depthStencilPixelFormat = MTLPixelFormatDepth32Float;
    renderer.setup(self.device);
    if (!interactive) return;
    panel = [NSView new];
    panel.wantsLayer = YES;
    panel.layer.cornerRadius = 11;
    panel.layer.backgroundColor = [NSColor colorWithWhite:.028 alpha:.65].CGColor;
    hint = [NSTextField labelWithString:@""];
    hint.textColor = NSColor.whiteColor;
    hint.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
    hint.alignment = NSTextAlignmentCenter;
    hint.maximumNumberOfLines = 0;
    hint.lineBreakMode = NSLineBreakByWordWrapping;
    [panel addSubview:hint];
    [self addSubview:panel];
    self.preferredFramesPerSecond = 60;
    self.autoResizeDrawable = NO;
    self.delegate = self;
    showUntil = CACurrentMediaTime() + 6;
    self.paused = NO;
}

- (void)toggleHelp:(id)sender {
    help = !help;
    showUntil = 0;
}

- (void)startTake:(id)sender {
    take.start(camera);
    renderer.preroll(camera.frame(1.f / Take21::defaultFps, self.bounds.size.width, self.bounds.size.height));
    lastTick = 0;
    help = false;
    showUntil = 0;
}

- (void)showSaved:(NSString *)path {
    NSString *folder = path.stringByDeletingLastPathComponent.stringByAbbreviatingWithTildeInPath;
    notice = [NSString stringWithFormat:@"保存しました   %@/\n%@", folder, path.lastPathComponent];
    noticeUntil = CACurrentMediaTime() + 4;
}

- (void)showError:(NSString *)detail {
    notice = [NSString stringWithFormat:@"保存できませんでした   %@", detail];
    noticeUntil = CACurrentMediaTime() + 6;
    fprintf(stderr, "%s\n", notice.UTF8String);
}

- (void)finishRecording {
    if (!capture.recording()) return;
    try {
        capture.finish();
        [self showSaved:recordPath];
    } catch (const CaptureFailure &failure) {
        capture.releaseWriter();
        [self showError:failure.detail];
    }
    record = false;
    recordPath = nil;
}

- (void)updateHint:(double)now {
    if (now - fpsStart > .5) {
        fps = count / (now - fpsStart);
        count = 0;
        fpsStart = now;
    }
    count++;
    bool summary = help || now < showUntil || camera.adjusting();
    bool notify = now < noticeUntil;
    panel.hidden = !(summary || showFPS || camera.paused || record || notify);
    if (panel.hidden) return;
    NSMutableArray *parts = [NSMutableArray array];
    if (record) [parts addObject:@"● REC"];
    if (camera.paused) [parts addObject:@"一時停止"];
    if (showFPS) [parts addObject:[NSString stringWithFormat:@"%.0f fps",fps]];
    if (summary) {
        [parts addObject:[NSString stringWithFormat:@"風 %.0f%%   波 ×%.2f   高度 %.1f m",
                         camera.wind * 100, camera.amplitude, camera.height]];
        [parts addObject:help ? @"H  閉じる" : @"ドラッグで見回す   4  21秒再生   H  操作方法"];
    }
    NSString *info = [parts componentsJoinedByString:@"     "];
    if (help) info = [info stringByAppendingString:
        @"\n\nドラッグ   見回す       スクロール   ズーム\n"
         "W A S D   移動       Q / E   下降・上昇       Shift   加速\n"
         "1  水面    2  俯瞰    3  逆光    4  21秒再生    0  初期状態\n\n"
         "風   [ 弱く   ] 強く       波   − 低く   ＋ または = 高く\n"
         "太陽   ← → 方角   ↓ ↑ 高度       長押しで連続調整\n"
         "Space   停止・再開       停止中も移動・調整できます\n"
         "F   FPS       P   撮影       R   録画       ~/Pictures/Ocean/"];
    if (notify) info = info.length ? [info stringByAppendingFormat:@"\n\n%@", notice] : notice;
    CGFloat maxWidth = self.bounds.size.width - 64;
    if (hint.preferredMaxLayoutWidth != maxWidth || ![hint.stringValue isEqualToString:info]) {
        hint.preferredMaxLayoutWidth = maxWidth;
        hint.stringValue = info;
        // Size each explicit line independently, allowing room for AppKit's
        // text insets and fallback fonts. Ask the field for its wrapped height
        // at the final width, including any extra status lines on narrow views.
        CGFloat width = 0;
        for (NSString *line in [info componentsSeparatedByString:@"\n"]) {
            auto natural = [line sizeWithAttributes:@{NSFontAttributeName:hint.font}];
            width = std::max(width, std::ceil(natural.width) + 24);
        }
        width = std::min(width, maxWidth);
        NSSize measured = [hint.cell cellSizeForBounds:NSMakeRect(0, 0, width, 4096)];
        hint.frame = NSMakeRect(15, 10, width, std::ceil(measured.height) + 6);
    }
    NSSize label = hint.frame.size;
    panel.frame = NSMakeRect(round((self.bounds.size.width - label.width - 30) / 2),
                              self.isFlipped ? self.bounds.size.height - label.height - 42 : 22,
                              label.width + 30, label.height + 20);
}

- (void)mouseDown:(NSEvent *)event { anchor = event.locationInWindow; }
- (void)mouseDragged:(NSEvent *)event {
    auto point = event.locationInWindow;
    take.manual(camera);
    camera.drag(point.x - anchor.x, point.y - anchor.y);
    anchor = point;
}
- (void)scrollWheel:(NSEvent *)event {
    take.manual(camera);
    camera.zoom(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? .10f : 2.f));
}
- (void)flagsChanged:(NSEvent *)event {
    camera.fast = event.modifierFlags & NSEventModifierFlagShift;
}
- (void)keyDown:(NSEvent *)event { if (!event.isARepeat) [self handle:event down:YES]; }
- (void)keyUp:(NSEvent *)event { [self handle:event down:NO]; }

- (void)handle:(NSEvent *)event down:(BOOL)pressed {
    auto chars = event.charactersIgnoringModifiers.lowercaseString;
    if (!chars.length) return;
    unichar key = [chars characterAtIndex:0];
    switch (key) {
        case NSLeftArrowFunctionKey: key = '<'; break;
        case NSRightArrowFunctionKey: key = '>'; break;
        case NSDownArrowFunctionKey: key = ','; break;
        case NSUpArrowFunctionKey: key = '.'; break;
        case 27:
            if (pressed && help) { help = false; showUntil = 0; }
            else if (pressed && self.window.styleMask & NSWindowStyleMaskFullScreen)
                [self.window toggleFullScreen:nil];
            return;
        case 'h': if (pressed) [self toggleHelp:nil]; return;
        case 'f': if (pressed) showFPS = !showFPS; return;
        case 'p': if (pressed) snapshot = true; return;
        case 'r': if (pressed) record = !record; return;
        case '4': if (pressed) [self startTake:nil]; return;
        case '0': if (pressed) renderer.reset(); break;
        case '1': case '2': case '3': if (pressed) renderer.resetView(); break;
    }
    if (key > 127) return;
    if (pressed && strchr("0123wasdqe[]-=+<>,. ", key)) take.manual(camera, key == ' ');
    camera.key(char(key), pressed);
    if (strchr("[]-=+qe0123", key)) showUntil = CACurrentMediaTime() + 2;
}

- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size {}
- (void)drawInMTKView:(MTKView *)view {
    NSSize native = [self convertSizeToBacking:self.bounds.size];
    if (native.width < 2 || native.height < 2) return;
    // Cap the interactive pixel budget on Retina displays, keeping the aspect ratio.
    double scale = std::min(1., std::sqrt(3100000. / (native.width * native.height)));
    CGSize pixels = CGSizeMake(2 * round(native.width * scale / 2), 2 * round(native.height * scale / 2));
    if (!CGSizeEqualToSize(pixels, self.drawableSize)) self.drawableSize = pixels;
    auto drawable = self.currentDrawable;
    auto depth = self.depthStencilTexture;
    if (!drawable || !depth) return;
    auto target = drawable.texture;
    const double now = CACurrentMediaTime();
    const float dt = lastTick ? std::clamp(now - lastTick, .0001, .08) : 1./60.;
    auto frame = take.advance(camera, now, dt, target.width, target.height);
    lastTick = now;
    if (capture.recording() && (!record || capture.resized(target))) [self finishRecording];
    auto command = renderer.draw(frame, dt, target, depth);
    if (snapshot || record) {
        try {
            capture.copy(command, target);
        } catch (const CaptureFailure &failure) {
            [self finishRecording];
            snapshot = record = false;
            [self showError:failure.detail];
        }
    }
    [command presentDrawable:drawable];
    [command commit];
    if (snapshot || record) [command waitUntilCompleted];
    if (snapshot) {
        snapshot = false;
        try {
            auto path = capturePath(@"png");
            capture.png(path);
            [self showSaved:path];
        } catch (const CaptureFailure &failure) {
            [self showError:failure.detail];
        }
    }
    if (record) {
        try {
            if (!capture.recording()) {
                recordPath = capturePath(@"mp4");
                capture.start(recordPath, true);
                recordEpoch = now;
            }
            capture.append(CMTimeMakeWithSeconds(now - recordEpoch, 600));
        } catch (const CaptureFailure &failure) {
            record = false;
            recordPath = nil;
            capture.releaseWriter();
            [self showError:failure.detail];
        }
    }
    [self updateHint:now];
}
@end

@interface OceanApp : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property (strong) NSWindow *window;
@property (strong) OceanView *view;
@end

@implementation OceanApp
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSMenu *main = [NSMenu new];
    auto application = [main addItemWithTitle:@"Ocean" action:nil keyEquivalent:@""];
    application.submenu = [NSMenu new];
    auto play = [application.submenu addItemWithTitle:@"21秒を再生（4）" action:@selector(startTake:) keyEquivalent:@""];
    [application.submenu addItem:NSMenuItem.separatorItem];
    [application.submenu addItemWithTitle:@"Ocean を終了" action:@selector(terminate:) keyEquivalent:@"q"];
    auto helpMenu = [[NSMenu alloc] initWithTitle:@"ヘルプ"];
    [main addItemWithTitle:@"ヘルプ" action:nil keyEquivalent:@""].submenu = helpMenu;
    auto controls = [helpMenu addItemWithTitle:@"操作方法の表示・非表示（H）"
                                        action:@selector(toggleHelp:) keyEquivalent:@""];
    NSApp.mainMenu = main;
    auto gpu = MTLCreateSystemDefaultDevice();
    require(gpu != nil, @"Metal GPU unavailable");
    auto visible = NSScreen.mainScreen.visibleFrame.size;
    bool take21 = [NSProcessInfo.processInfo.arguments containsObject:@"--take21"];
    double aspect = take21 ? double(takeWidth) / takeHeight : 16./9.;
    auto width = std::floor(std::min({1280., visible.width * .9, visible.height * (take21 ? .83 * aspect : 1.48)}));
    auto rect = NSMakeRect(0, 0, width, std::floor(width / aspect));
    self.view = [[OceanView alloc] initWithFrame:rect device:gpu];
    [self.view configure:YES];
    play.target = self.view;
    if (take21) [self.view startTake:nil];
    controls.target = self.view;
    self.window = [[NSWindow alloc] initWithContentRect:rect
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                  NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    self.window.title = @"Ocean";
    self.window.releasedWhenClosed = NO;
    self.window.contentMinSize = NSMakeSize(540,300);
    self.window.contentView = self.view;
    self.window.delegate = self;
    [self.window center];
    [self.window makeFirstResponder:self.view];
    [self.window makeKeyAndOrderFront:nil];
}
- (void)windowDidResignKey:(NSNotification *)notification { self.view->camera.release(); }
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender { return YES; }
- (void)applicationWillTerminate:(NSNotification *)notification { [self.view finishRecording]; }
@end

// Deliver only local NSEvents to the same responder as the window. No global
// event posting, WindowServer capture, accessibility permission or input focus.
static void playEvent(OceanView *view, const std::string &line) {
    std::istringstream row(line);
    std::string action, key;
    row >> action;
    if (action == "drag") {
        float dx, dy;
        require(bool(row >> dx >> dy), @"Expected drag dx dy");
        auto mouse = [](NSEventType type, CGFloat x, CGFloat y) {
            return [NSEvent mouseEventWithType:type location:NSMakePoint(x,y) modifierFlags:0
                timestamp:CACurrentMediaTime() windowNumber:0 context:nil eventNumber:1 clickCount:1 pressure:1];
        };
        [view mouseDown:mouse(NSEventTypeLeftMouseDown, 100, 100)];
        [view mouseDragged:mouse(NSEventTypeLeftMouseDragged, 100 + dx, 100 - dy)];
        [view mouseUp:mouse(NSEventTypeLeftMouseUp, 100 + dx, 100 - dy)];
        return;
    }
    require(action == "down" || action == "up" || action == "tap", @"Expected tap, down, up or drag");
    row >> key;
    static const std::map<std::string, unichar> named = {
        {"space", ' '}, {"left", NSLeftArrowFunctionKey}, {"right", NSRightArrowFunctionKey},
        {"up", NSUpArrowFunctionKey}, {"down", NSDownArrowFunctionKey}
    };
    require(named.count(key) || key.length() == 1 || key == "shift", @"Unknown key");
    const unichar code = named.count(key) ? named.at(key) : key[0];
    NSString *str = [NSString stringWithCharacters:&code length:1];
    for (bool down : {true, false}) {
        if ((action == "down" && !down) || (action == "up" && down)) continue;
        bool shift = key == "shift";
        NSEventType type = shift ? NSEventTypeFlagsChanged : down ? NSEventTypeKeyDown : NSEventTypeKeyUp;
        auto event = [NSEvent keyEventWithType:type location:NSZeroPoint
            modifierFlags:(shift && down ? NSEventModifierFlagShift : 0)
            timestamp:CACurrentMediaTime() windowNumber:0 context:nil characters:str
            charactersIgnoringModifiers:str isARepeat:NO keyCode:0];
        if (shift) [view flagsChanged:event];
        else if (down) [view keyDown:event];
        else [view keyUp:event];
    }
}

static void renderBatch(NSArray<NSString *> *args) {
    auto option = ^NSString *(NSString *key) {
        auto pos = [args indexOfObject:key];
        if (pos == NSNotFound) return nil;
        require(pos+1 < args.count, @"Missing option value");
        return args[pos+1];
    };
    const bool take21 = [args containsObject:@"--take21"];
    const int fps = option(@"--fps") ? option(@"--fps").intValue : (take21 ? Take21::defaultFps : 30);
    require(fps >= 1 && fps <= 240, @"Invalid fps");
    int frames = option(@"--frames").intValue, width = 1280, height = 720;
    if (take21) {
        require(!option(@"--frames") || frames == Take21::duration * fps, @"--take21 needs exactly 21 seconds");
        require(!option(@"--events") && !option(@"--view") && !option(@"--wind") &&
                !option(@"--wave") && !option(@"--time"), @"--take21 sets its own camera, sea and clock");
        frames = Take21::duration * fps;
        width = takeWidth;
        height = takeHeight;
    }
    if (auto size = option(@"--size"))
        require(sscanf(size.UTF8String, "%dx%d", &width, &height) == 2, @"Expected --size WIDTHxHEIGHT");
    require(frames > 0 && width >= 64 && height >= 64 &&
            width <= 8192 && height <= 8192, @"Invalid frame count or size");
    NSString *movie = option(@"--record"), *png = option(@"--png");
    std::multimap<int, std::string> events;
    if (auto path = option(@"--events")) {
        std::ifstream file(path.fileSystemRepresentation);
        require(file.good(), @"Cannot read input script");
        for (std::string line; std::getline(file, line); ) {
            std::istringstream row(line);
            row >> std::ws;
            if (row.eof() || row.peek() == '#') continue;
            int index;
            require(bool(row >> index) && index >= 0 && index < frames, @"Event frame outside range");
            std::string command;
            std::getline(row, command);
            events.emplace(index, command);
        }
    }
    FILE *trace = nullptr;
    if (auto path = option(@"--trace")) {
        trace = fopen(path.fileSystemRepresentation, "wx");
        require(trace != nullptr, @"Use a new CSV path");
        fprintf(trace, "frame,time,x,y,z,water,forwardX,forwardY,forwardZ,wind,wave,sunX,sunY,sunZ,paused,gpu_ms%s\n",
                take21 ? ",take_seconds,vfov" : "");
    }

    auto gpu = MTLCreateSystemDefaultDevice();
    require(gpu != nil, @"Metal GPU unavailable");
    auto view = [[OceanView alloc] initWithFrame:NSMakeRect(0,0,width,height) device:gpu];
    [view configure:NO];
    if (take21) [view startTake:nil];
    if (auto preset = option(@"--view")) {
        require(preset.intValue > 0 && preset.intValue <= 3, @"Use --view 1, 2 or 3");
        playEvent(view, "tap " + std::to_string(preset.intValue));
    }
    if (auto start = option(@"--time")) view->camera.time = start.floatValue;
    if (auto wind = option(@"--wind")) view->camera.wind = std::clamp(wind.floatValue, 0.f, 1.f);
    if (auto wave = option(@"--wave")) view->camera.amplitude = std::clamp(wave.floatValue, .35f, 1.7f);
    auto desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                   width:width height:height mipmapped:NO];
    desc.usage = MTLTextureUsageRenderTarget;
    desc.storageMode = MTLStorageModePrivate;
    auto target = [gpu newTextureWithDescriptor:desc];
    desc.pixelFormat = MTLPixelFormatDepth32Float;
    auto depth = [gpu newTextureWithDescriptor:desc];
    require(target && depth, @"Offscreen allocation failed");

    double start = CACurrentMediaTime(), gpuTime = 0;
    for (int i = 0; i < frames; ++i) @autoreleasepool {
        auto range = events.equal_range(i);
        for (auto it = range.first; it != range.second; ++it) playEvent(view, it->second);
        auto &renderer = view->renderer;
        auto &capture = view->capture;
        auto f = view->take.advance(view->camera, double(i) / fps, 1.f/fps, width, height, fps);
        auto command = renderer.draw(f, 1.f/fps, target, depth);
        bool savePng = png && i == frames - 1;
        if (movie || savePng) capture.copy(command, target);
        [command commit];
        [command waitUntilCompleted];
        double elapsed = command.GPUEndTime - command.GPUStartTime;
        gpuTime += elapsed;
        if (trace) {
            f = renderer.renderedView();
            fprintf(trace, "%d,%.6f,%.5f,%.5f,%.5f,%.5f,%.6f,%.6f,%.6f,%.4f,%.4f,%.5f,%.5f,%.5f,%d,%.4f",
                i, f.eyeTime.w, f.eyeTime.x, f.eyeTime.y, f.eyeTime.z, renderer.surface(),
                f.forwardDt.x, f.forwardDt.y, f.forwardDt.z, f.sea.x, f.sea.y, f.sun.x, f.sun.y, f.sun.z,
                view->camera.paused, elapsed * 1.e3);
            if (take21) fprintf(trace, ",%.9f,%.6f", double(i) / fps, view->camera.fov);
            fputc('\n', trace);
        }
        if (movie) {
            if (i == 0) capture.start(movie, false, take21 ? fps : 0);
            capture.append(CMTimeMake(i, fps));
        }
        if (savePng) capture.png(png);
    }
    view->capture.finish(take21 ? CMTimeMake(frames, fps) : kCMTimeInvalid);
    if (trace) fclose(trace);
    double elapsed = CACurrentMediaTime() - start;
    printf("%dx%d frames=%d events=%zu elapsed=%.3f s throughput=%.2f fps gpu=%.2f ms/frame\n",
           width, height, frames, events.size(), elapsed, frames / elapsed, 1000. * gpuTime / frames);
}

int main() {
    @autoreleasepool {
        [NSApplication sharedApplication];
        auto args = NSProcessInfo.processInfo.arguments;
        bool exportTake = [args containsObject:@"--take21"] &&
            ([args containsObject:@"--record"] || [args containsObject:@"--trace"] || [args containsObject:@"--png"]);
        if ([args containsObject:@"--frames"] || exportTake) {
            [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
            try {
                renderBatch(args);
            } catch (const CaptureFailure &failure) {
                fprintf(stderr, "%s\n", failure.detail.UTF8String);
                return 1;
            }
        } else {
            [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
            auto delegate = [OceanApp new];
            NSApp.delegate = delegate;
            [NSApp run];
            (void)delegate.window;
        }
    }
    return 0;
}
