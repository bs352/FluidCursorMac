#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <ApplicationServices/ApplicationServices.h>
#import <atomic>
#import <map>
#include <dlfcn.h>
#import <vector>
#include <cmath>
#include <cstring>

#include "platform.h"
#include "renderer.h"
#include "motion_engine.h"

// ---------------------------------------------------------------------------
// AX-based best-effort cursor shape detection (I-beam / hand).
// macOS has no public API for the current cursor type; hit-testing the element
// under the pointer via Accessibility gives us text fields and links.
// ---------------------------------------------------------------------------
namespace {

std::atomic<bool> gAxTrusted{false};
std::atomic<int> gDetectedShape{0}; // fc::CursorShape
std::atomic<bool> gAxInFlight{false};
double gLastAxHop = -10.0;

int ProbeAxShape(CGPoint q) {
    AXUIElementRef sys = AXUIElementCreateSystemWide();
    if (!sys) return 0;
    AXUIElementSetMessagingTimeout(sys, 0.12f);
    AXUIElementRef el = nullptr;
    if (AXUIElementCopyElementAtPosition(sys, static_cast<float>(q.x), static_cast<float>(q.y), &el) != kAXErrorSuccess || !el) {
        CFRelease(sys);
        return 0;
    }
    bool isText = false;
    bool isLink = false;
    AXUIElementRef cur = static_cast<AXUIElementRef>(CFRetain(el));
    for (int depth = 0; depth < 6 && cur; ++depth) {
        CFTypeRef roleVal = nullptr;
        if (AXUIElementCopyAttributeValue(cur, kAXRoleAttribute, &roleVal) == kAXErrorSuccess && roleVal) {
            if (CFGetTypeID(roleVal) == CFStringGetTypeID()) {
                CFStringRef role = static_cast<CFStringRef>(roleVal);
                if (CFEqual(role, kAXTextFieldRole) || CFEqual(role, kAXTextAreaRole) ||
                    CFEqual(role, kAXComboBoxRole)) {
                    isText = true;
                } else if (CFStringCompare(role, CFSTR("AXLink"), 0) == kCFCompareEqualTo) {
                    isLink = true;
                }
            }
            CFRelease(roleVal);
        }
        if (isText || isLink) break;
        CFTypeRef parent = nullptr;
        AXUIElementRef next = nullptr;
        if (AXUIElementCopyAttributeValue(cur, kAXParentAttribute, &parent) == kAXErrorSuccess && parent) {
            next = static_cast<AXUIElementRef>(CFRetain(parent));
            CFRelease(parent);
        }
        CFRelease(cur);
        cur = next;
    }
    if (cur) CFRelease(cur);
    CFRelease(el);
    CFRelease(sys);
    if (isText) return static_cast<int>(fc::CursorShape::IBeam);
    if (isLink) return static_cast<int>(fc::CursorShape::Hand);
    return static_cast<int>(fc::CursorShape::Arrow);
}

void MaybeDetectShape(CGPoint q, double now) {
    if (!gAxTrusted.load(std::memory_order_relaxed)) return;
    if (gAxInFlight.exchange(true)) return;
    if (now - gLastAxHop < 0.08) {
        gAxInFlight.store(false);
        return;
    }
    gLastAxHop = now;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int shape = ProbeAxShape(q);
        gDetectedShape.store(shape, std::memory_order_relaxed);
        gAxInFlight.store(false);
    });
}

// ---------------------------------------------------------------------------
// Global cursor hiding.
// CGDisplayHideCursor alone proved unreliable on modern macOS (it is a
// per-display reference count and foreground apps/cursor-areas re-show it).
// Instead use the CoreGraphics "SetsCursorInBackground" connection property,
// which lets a background app drive the system cursor, and flush a fully
// transparent NSCursor image while the overlay is active. The cursor state
// belongs to our connection, so it is released automatically when we exit.
// ---------------------------------------------------------------------------
using CgsMainConnectionFn = int (*)();
using CgsSetConnectionPropertyFn = CGError (*)(int, int, CFStringRef, CFTypeRef);

struct CgsCursorBridge {
    CgsMainConnectionFn mainConn = nullptr;
    CgsSetConnectionPropertyFn setProp = nullptr;
    int conn = 0;
    NSCursor* transparent = nil;
    bool backgroundSet = false;
    bool hiddenApplied = false;

    void Ensure() {
        if (transparent) return;
        mainConn = reinterpret_cast<CgsMainConnectionFn>(dlsym(RTLD_DEFAULT, "CGSMainConnectionID"));
        setProp = reinterpret_cast<CgsSetConnectionPropertyFn>(dlsym(RTLD_DEFAULT, "CGSSetConnectionProperty"));
        if (mainConn) conn = mainConn();
        NSImage* img = [[NSImage alloc] initWithSize:NSMakeSize(16.0, 16.0)];
        transparent = [[NSCursor alloc] initWithImage:img hotSpot:NSZeroPoint];
    }

    void ApplyHidden() {
        Ensure();
        if (!transparent) return;
        if (setProp && mainConn && !backgroundSet) {
            if (setProp(conn, conn, CFSTR("SetsCursorInBackground"), kCFBooleanTrue) == kCGErrorSuccess) {
                backgroundSet = true;
            }
        }
        // Primary: hide the cursor itself. Unlike setting a transparent image,
        // the hidden flag is not undone by other apps updating their cursor
        // while the pointer moves over controls — which caused the system
        // pointer to flicker through between our per-frame re-applies.
        if (!hiddenApplied) {
            [NSCursor hide];
            hiddenApplied = true;
        }
        // Fallback in case the hide flag is ignored: keep flushing the
        // transparent cursor image every frame.
        [transparent set];
    }

    void Restore() {
        if (hiddenApplied) {
            [NSCursor unhide];
            hiddenApplied = false;
        }
        if (backgroundSet && setProp) {
            setProp(conn, conn, CFSTR("SetsCursorInBackground"), kCFBooleanFalse);
            backgroundSet = false;
        }
        [[NSCursor arrowCursor] set];
    }
};

CgsCursorBridge gCursorBridge;

} // namespace

// ---------------------------------------------------------------------------
// Overlay view: transparent, click-through, Metal-backed layer.
// ---------------------------------------------------------------------------
@interface FCOverlayView : NSView
@end

@implementation FCOverlayView
- (CALayer*)makeBackingLayer { return [CAMetalLayer layer]; }
- (BOOL)isOpaque { return NO; }
- (BOOL)acceptsFirstResponder { return NO; }
- (NSView*)hitTest:(NSPoint)point { (void)point; return nil; }
@end

// ---------------------------------------------------------------------------
// Driver: CADisplayLink while animating, 60 Hz NSTimer poll while idle.
// ---------------------------------------------------------------------------
@interface FCTickDriver : NSObject {
@public
    fc::MacPlatform* platform;
    CADisplayLink* link;
    NSTimer* idleTimer;
}
- (void)startWithView:(NSView*)view;
- (void)stop;
@end

namespace fc {

struct ScreenEntry {
    uint32_t displayId = 0;
    float qx = 0, qy = 0, wQ = 0, hQ = 0; // Quartz global points
    float scale = 1.0f;
    float refreshHz = 60.0f;
    NSWindow* window = nil;
    NSView* view = nil;
    RenderSurface surface{};
};

struct MacPlatform::Impl {
    AppConfig cfg{};
    bool enabled = true;

    MotionEngine engine;
    MetalRenderer renderer;
    std::vector<ScreenEntry> screens;
    std::vector<RenderSurface*> surfacePtrs;

    bool initialized = false;
    bool wasVisible = false;
    bool needStaticFrame = true;
    bool prevDown = false;
    float lastX = 0, lastY = 0;
    bool haveLast = false;
    CursorShape prevShape = CursorShape::Arrow;

    double lastAxTrustCheck = -10.0;
    double lastRaiseSec = -10.0;
    double lastFrontCheck = -10.0;
    bool frontDisabled = false;

    FCTickDriver* driver = nil;

    NSView* AnyView() const { return screens.empty() ? nil : screens[0].view; }

    void RaiseOverlays() {
        for (auto& s : screens) {
            if (s.window) [s.window orderFrontRegardless];
        }
    }

    ScreenEntry* ScreenAt(CGPoint q) {
        for (auto& s : screens) {
            if (q.x >= s.qx && q.x < s.qx + s.wQ && q.y >= s.qy && q.y < s.qy + s.hQ) return &s;
        }
        return nullptr;
    }

    void DestroyOverlays() {
        gCursorBridge.Restore();
        for (auto& s : screens) {
            if (s.window) {
                [s.window orderOut:nil];
                [s.window close];
                s.window = nil;
                s.view = nil;
            }
        }
        screens.clear();
        surfacePtrs.clear();
    }

    void BuildOverlays() {
        const CGFloat primaryH = CGDisplayBounds(CGMainDisplayID()).size.height;
        CGDirectDisplayID ids[16];
        uint32_t count = 0;
        if (CGGetActiveDisplayList(16, ids, &count) != kCGErrorSuccess) count = 0;
        NSArray<NSScreen*>* nsScreens = [NSScreen screens];
        for (uint32_t i = 0; i < count; ++i) {
            uint32_t did = ids[i];
            NSScreen* match = nil;
            for (NSScreen* ns in nsScreens) {
                NSNumber* num = ns.deviceDescription[@"NSScreenNumber"];
                if (num && num.unsignedIntValue == did) { match = ns; break; }
            }
            if (!match) continue;
            CGRect b = CGDisplayBounds(static_cast<CGDirectDisplayID>(did));
            if (b.size.width < 1 || b.size.height < 1) continue;

            ScreenEntry e{};
            e.displayId = did;
            e.qx = static_cast<float>(b.origin.x);
            e.qy = static_cast<float>(b.origin.y);
            e.wQ = static_cast<float>(b.size.width);
            e.hQ = static_cast<float>(b.size.height);
            e.scale = static_cast<float>(match.backingScaleFactor);
            if (e.scale < 1.0f) e.scale = 1.0f;
            e.refreshHz = 60.0f;
            if (@available(macOS 12.0, *)) {
                NSInteger fps = match.maximumFramesPerSecond;
                if (fps >= 30) e.refreshHz = static_cast<float>(fps);
            }

            const CGFloat cocoaY = primaryH - (b.origin.y + b.size.height);
            NSRect frame = NSMakeRect(b.origin.x, cocoaY, b.size.width, b.size.height);
            NSWindow* win = [[NSWindow alloc] initWithContentRect:frame
                                                        styleMask:NSWindowStyleMaskBorderless
                                                          backing:NSBackingStoreBuffered
                                                            defer:NO];
            // Sit just under the system cursor layer so nothing drawn by other
            // apps or system UI (menus, Spotlight, fullscreen players at
            // screenSaver level, etc.) can cover the custom pointer.
            win.level = static_cast<NSWindowLevel>(CGWindowLevelForKey(kCGCursorWindowLevelKey) - 1);
            win.opaque = NO;
            win.backgroundColor = [NSColor clearColor];
            win.hasShadow = NO;
            win.ignoresMouseEvents = YES;
            win.releasedWhenClosed = NO;
            win.movable = NO;
            win.excludedFromWindowsMenu = YES;
            win.hidesOnDeactivate = NO;
            win.animationBehavior = NSWindowAnimationBehaviorNone;
            // Stationary (and NOT Transient — mutually exclusive; Transient
            // is hidden by Exposé/Show Desktop) keeps the overlay visible and
            // pinned during Mission Control and Show Desktop.
            win.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                     NSWindowCollectionBehaviorStationary |
                                     NSWindowCollectionBehaviorFullScreenAuxiliary |
                                     NSWindowCollectionBehaviorIgnoresCycle |
                                     NSWindowCollectionBehaviorCanJoinAllApplications;
            win.sharingType = cfg.excludeFromCapture ? NSWindowSharingNone : NSWindowSharingReadOnly;

            FCOverlayView* view = [[FCOverlayView alloc] initWithFrame:NSMakeRect(0, 0, b.size.width, b.size.height)];
            view.wantsLayer = YES;
            CAMetalLayer* layer = static_cast<CAMetalLayer*>(view.layer);
            layer.opaque = NO;
            layer.contentsScale = e.scale;
            layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
            layer.framebufferOnly = YES;
            layer.contentsGravity = kCAGravityTopLeft;
            layer.drawableSize = CGSizeMake(std::round(b.size.width * e.scale), std::round(b.size.height * e.scale));
            win.contentView = view;
            [win orderFrontRegardless];

            e.window = win;
            e.view = view;
            e.surface.layer = (__bridge void*)layer;
            e.surface.originQx = e.qx;
            e.surface.originQy = e.qy;
            e.surface.widthQ = e.wQ;
            e.surface.heightQ = e.hQ;
            e.surface.scale = e.scale;
            e.surface.hasDrawnContent = false;
            screens.push_back(e);
        }
        surfacePtrs.clear();
        for (auto& s : screens) surfacePtrs.push_back(&s.surface);
    }

    void ApplySharingType() {
        for (auto& s : screens) {
            if (s.window) {
                s.window.sharingType = cfg.excludeFromCapture ? NSWindowSharingNone : NSWindowSharingReadOnly;
            }
        }
    }

    bool IsFrontmostDisabled(double now) {
        if (now - lastFrontCheck < 0.5) return frontDisabled;
        lastFrontCheck = now;
        frontDisabled = false;
        if (cfg.disabledProcesses.empty()) return false;
        NSRunningApplication* app = NSWorkspace.sharedWorkspace.frontmostApplication;
        if (!app || app.processIdentifier == getpid()) return false;
        NSString* exe = app.executableURL.lastPathComponent;
        NSString* name = app.localizedName;
        NSString* bundle = app.bundleIdentifier;
        for (const auto& raw : cfg.disabledProcesses) {
            NSString* entry = [NSString stringWithUTF8String:raw.c_str()];
            if (!entry.length) continue;
            if ((exe && [entry caseInsensitiveCompare:exe] == NSOrderedSame) ||
                (name && [entry caseInsensitiveCompare:name] == NSOrderedSame) ||
                (bundle && [entry caseInsensitiveCompare:bundle] == NSOrderedSame)) {
                frontDisabled = true;
                break;
            }
        }
        return frontDisabled;
    }
};

} // namespace fc

// --- Driver implementation -------------------------------------------------

@implementation FCTickDriver
- (void)startWithView:(NSView*)view {
    [self stop];
    if (!view || !platform) return;
    link = [view displayLinkWithTarget:self selector:@selector(onLink:)];
    if (link) {
        [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        link.paused = NO;
    }
    idleTimer = [NSTimer timerWithTimeInterval:1.0 / 60.0
                                        target:self
                                      selector:@selector(onIdle:)
                                      userInfo:nil
                                       repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:idleTimer forMode:NSRunLoopCommonModes];
}

- (void)stop {
    if (link) {
        [link invalidate];
        link = nil;
    }
    if (idleTimer) {
        [idleTimer invalidate];
        idleTimer = nil;
    }
}

- (void)onLink:(CADisplayLink*)l {
    (void)l;
    if (!platform) return;
    bool keep = platform->Tick(CACurrentMediaTime());
    if (!keep && link && !link.paused) {
        link.paused = YES;
    }
}

- (void)onIdle:(NSTimer*)t {
    (void)t;
    if (!platform) return;
    bool keep = platform->Tick(CACurrentMediaTime());
    if (keep && link) {
        link.paused = NO;
    }
}

- (void)dealloc {
    [self stop];
}
@end

// --- MacPlatform -----------------------------------------------------------

namespace fc {

MacPlatform::MacPlatform() = default;
MacPlatform::~MacPlatform() { Shutdown(); }

bool MacPlatform::Init(std::string* err) {
    impl_ = new Impl();
    impl_->cfg = AppConfig{};
    if (!impl_->renderer.Initialize()) {
        if (err) *err = "Metal renderer initialization failed (no GPU / shader compile error)";
        return false;
    }
    gAxTrusted.store(AXIsProcessTrusted());
    impl_->BuildOverlays();
    if (impl_->screens.empty()) {
        if (err) *err = "No active displays found";
        return false;
    }
    impl_->driver = [[FCTickDriver alloc] init];
    impl_->driver->platform = this;
    [impl_->driver startWithView:impl_->AnyView()];
    impl_->initialized = true;
    return true;
}

void MacPlatform::Shutdown() {
    if (!impl_) return;
    if (impl_->driver) {
        [impl_->driver stop];
        impl_->driver = nil;
    }
    impl_->DestroyOverlays();
    impl_->renderer.Shutdown();
    delete impl_;
    impl_ = nullptr;
}

void MacPlatform::SetConfig(const AppConfig& cfg) {
    if (!impl_) return;
    const bool captureChanged = impl_->cfg.excludeFromCapture != cfg.excludeFromCapture;
    impl_->cfg = cfg;
    if (captureChanged) impl_->ApplySharingType();
}

const AppConfig& MacPlatform::Config() const {
    static AppConfig dummy;
    return impl_ ? impl_->cfg : dummy;
}

void MacPlatform::SetEnabled(bool enabled) {
    if (!impl_) return;
    impl_->enabled = enabled;
}

bool MacPlatform::Enabled() const {
    return impl_ ? impl_->enabled : false;
}

void MacPlatform::ReassertTopmost() {
    if (!impl_ || !impl_->initialized) return;
    impl_->RaiseOverlays();
}

void MacPlatform::ScreensDidChange() {
    if (!impl_ || !impl_->initialized) return;
    [impl_->driver stop];
    impl_->DestroyOverlays();
    impl_->BuildOverlays();
    impl_->needStaticFrame = true;
    impl_->wasVisible = false;
    impl_->haveLast = false;
    [impl_->driver startWithView:impl_->AnyView()];
}

void MacPlatform::RequestAccessibility() {
    NSDictionary* opts = @{ (__bridge NSString*)kAXTrustedCheckOptionPrompt: @YES };
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
}

bool MacPlatform::Tick(double now) {
    if (!impl_ || !impl_->initialized || impl_->screens.empty()) return false;
    Impl& I = *impl_;

    // macOS can demote the overlay below other windows after Space switches,
    // app activations or Mission Control; re-assert topmost order periodically
    // (event-driven re-asserts also arrive via ReassertTopmost()).
    if (now - I.lastRaiseSec >= 1.0) {
        I.lastRaiseSec = now;
        I.RaiseOverlays();
    }

    // Refresh Accessibility trust occasionally (user may grant it while running).
    if (now - I.lastAxTrustCheck > 2.0) {
        I.lastAxTrustCheck = now;
        bool trusted = AXIsProcessTrusted();
        if (trusted != gAxTrusted.load()) gAxTrusted.store(trusted);
        if (!trusted) gDetectedShape.store(static_cast<int>(CursorShape::Arrow));
    }

    CGEventRef ev = CGEventCreate(nullptr);
    CGPoint q = ev ? CGEventGetLocation(ev) : CGPointZero;
    if (ev) CFRelease(ev);

    ScreenEntry* scr = I.ScreenAt(q);
    if (!scr) return false;
    const float scale = scr->scale;
    (void)scr;
    const float px = static_cast<float>(q.x) * scale;
    const float py = static_cast<float>(q.y) * scale;

    const bool effective = I.enabled && !I.IsFrontmostDisabled(now);

    const NSUInteger mask = [NSEvent pressedMouseButtons] & 0x7;
    const bool down = mask != 0;

    if (!effective) {
        if (I.wasVisible) {
            MotionSnapshot empty{};
            I.renderer.RenderFrame(I.surfacePtrs, empty, I.cfg, false, false, true);
            gCursorBridge.Restore();
            I.wasVisible = false;
            I.needStaticFrame = true;
            I.haveLast = false;
            I.engine.Reset(px, py, now, scale, CursorShape::Arrow);
        }
        I.prevDown = down;
        return false;
    }

    if (!I.wasVisible) {
        I.engine.Reset(px, py, now, scale, CursorShape::Arrow);
        I.wasVisible = true;
        I.needStaticFrame = true;
        I.haveLast = false;
        I.prevShape = CursorShape::Arrow;
        I.prevDown = false;
    }

    if (down != I.prevDown) {
        I.engine.OnMouseButton(down, px, py, now);
        I.prevDown = down;
        I.needStaticFrame = true;
    }

    MaybeDetectShape(q, now);
    CursorShape shape = static_cast<CursorShape>(gDetectedShape.load(std::memory_order_relaxed));
    if (shape == CursorShape::Hand && down) shape = CursorShape::Grabbing;

    // Re-apply the transparent cursor every frame: other apps reset their
    // cursor on hover, and the macOS hide count alone is not reliable.
    gCursorBridge.ApplyHidden();

    if (!I.haveLast || px != I.lastX || py != I.lastY) {
        I.engine.PushSample(px, py, now);
        I.lastX = px;
        I.lastY = py;
        I.haveLast = true;
        I.needStaticFrame = true;
    }
    if (shape != I.prevShape) {
        I.prevShape = shape;
        I.needStaticFrame = true;
    }

    MotionSnapshot snap = I.engine.Step(now, scale, I.cfg, true, shape);

    if (!snap.isIdle || I.needStaticFrame) {
        const bool submitted = I.renderer.RenderFrame(I.surfacePtrs, snap, I.cfg, true, true,
                                                      snap.isIdle || I.needStaticFrame);
        if (submitted) I.needStaticFrame = false;
        if (!snap.isIdle) return true;
    }
    return false;
}

} // namespace fc
