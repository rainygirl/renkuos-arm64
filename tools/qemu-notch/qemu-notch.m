// Let QEMU's cocoa display cover the whole screen in full screen, including
// the strip either side of a MacBook's camera notch, while staying a normal
// macOS full-screen window: its own Space, with Cmd-Tab, Mission Control and
// three-finger swipes reaching other apps.
//
// QEMU 10's ui/cocoa.m uses macOS native full screen
// (-[NSWindow toggleFullScreen:]), and macOS keeps a native full-screen
// window below the camera housing: 1470x923 of a 1470x956 pt screen, whatever
// the window asks for (-setFrame: after entering, -constrainFrameRect:toScreen:
// and a full-size content view were all tried and ignored). A borderless
// window over the menu bar does cover the housing, but is not full screen:
// no Space of its own, and other apps cannot be brought in front of it.
//
// What does both: a window with NSWindowCollectionBehaviorFullScreenAuxiliary
// lives in the full-screen window's Space and may cover the whole screen. So
// once QEMU's window has entered full screen, its view (QemuCocoaView) moves
// into such a borderless window, made the size of the screen; before full
// screen ends it moves back. The full-screen window itself stays underneath
// and keeps the Space. Everything QEMU learnt from its window delegate is
// forwarded: a resize updates the guest's bounds and size, losing key focus
// releases keys and the mouse, and Cmd-F still leaves full screen.
//
// What the guest is offered: QEMU_NOTCH_SIZE=<w>x<h> (run-qemu-renku-arm64.sh
// sets it to the panel's own resolution, 2560x1664 on a 13" MacBook
// Air) is the resolution full screen proposes instead of the screen's size in
// points, together with the display's real physical size in the EDID. RenkuOS
// does the Retina part itself: R Retina's rretina_resize takes the proposed
// size at host_scale 1 (UI scale Automatic), and app_server picks the UI
// scale from the EDID's pixel density.
//
// Another display: with QEMU_NOTCH_FOLLOW=1 (the launcher's own choice of
// resolution, no RENKU_RES), full screen that lands on another display than
// the one it started on -- an external monitor plugged in or out, the lid
// closed -- proposes that display's own resolution (its native mode: the
// panel's pixels, times QEMU_NOTCH_GUEST_SCALE) and size; renku_resize in the
// guest (0050) takes the new size and, at a new pixel density, the UI scale
// with it. Back on the first display, the launcher's size again. In a window
// QEMU passes a new display's size on by itself.
//
// Several displays: full screen on a Mac with more than one display spans
// them all, as seamless mode does (below): RenkuOS's screen is the union of
// the displays' frames, the full-screen display's part of it the size full
// screen proposes there (so in its pixels), the others at the same scale,
// and the gaps between displays unseen -- 7680x4320 at most, virtio_gpu's
// largest mode. QEMU's view still shows the full-screen display's part (its
// bounds are that part of the guest's screen, and the pointer QEMU passes on
// is put back into the whole screen's coordinates); every other display
// gets a borderless window of this dylib's, over its menu bar, showing its
// part of QEMU's picture of the screen, repainted where QEMU marks changes,
// and passing the pointer on over QMP (QEMU_SEAMLESS_QMP) -- keys go to
// QEMU's view as ever, the windows never being key. They hide while QEMU
// is not the active app. renku_windows is told which part is the main
// display's ("displays", arm64-patch 0112): centered windows, alerts and
// the Deskbar go there. A display plugged in or out spans again, or goes
// back to one. Needs seamless's channel (QEMU_SEAMLESS_PORT and _QMP);
// QEMU_NOTCH_DISPLAYS=1 keeps full screen on one display.
//
// app_server picks that scale once, when it starts, and the guest reaches it
// in a few seconds - sooner than a QEMU started from a background shell gets
// into full screen, if it does at all (macOS ignores the full-screen request
// of an app that is not active). That boot saw the first, 640x416 pt window:
// a 13x8 cm display, 516 dpi, the largest UI scale. With
// QEMU_NOTCH_QMP=<qmp socket> (QEMU started with -S) the guest is held until
// full screen has proposed the panel's size, then started with QMP "cont" --
// or after 30 s regardless; and an app that was started in the background
// enters full screen when it is first brought forward.
//
// Quitting (close button, Cmd-Q): with QEMU_GRACEFUL_QMP=<qmp socket> the
// first quit does not end QEMU, which would cut the guest off mid-write;
// it sends QMP "system_powerdown" instead, and run-qemu-renku-arm64.sh,
// listening for that, asks the guest to shut down (the guest powers QEMU
// off itself once it has). Quitting again within a minute is QEMU's own
// quit, confirmation and all, for a guest that does not answer. With
// QEMU_SUSPEND_MARK=<file> as well (sessions saved for resuming), the quit
// stops the guest instead (QMP "stop"), leaving that file for the script to
// tell this STOP from others; it saves the session and quits QEMU.
// QEMU_NOTCH_DISABLE=1 keeps only this, file dropping (below) and the App
// Nap opt-out, leaving full screen to QEMU.
//
// Dropping files: with QEMU_DROP_URL=<WebDAV folder URL ending in />, files
// and folders dragged from the Finder onto QEMU's window are copied there
// (run-qemu-renku-arm64.sh gives the guest's Desktop through renku_webdavd's
// share, so they appear on RenkuOS's desktop) -- PUT for files, MKCOL for
// folders, a name already taken getting " 2", " 3", ... before its
// extension. A failure beeps and is logged. With QEMU_DROP_STAGING_URL as
// well (~/config/cache/renku-drops/ in the guest) and renku_drop running
// there (arm64-patch 0062; it leaves .ready in that folder), what is dropped
// is uploaded into <id>/ there instead, and a request, <id>.drop (put as
// <id>.part and moved: never seen half written), names it and where on the
// screen it was dropped, as fractions of the view; renku_drop moves it into
// the folder window under that point (see src/bin/renku_drop.cpp).
//
// Loaded with DYLD_INSERT_LIBRARIES.
#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <Carbon/Carbon.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdatomic.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <pthread.h>
#include <Hypervisor/Hypervisor.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

@interface QNOverlay : NSWindow
@property(weak) NSWindow* fullScreenWindow;
@end
@implementation QNOverlay
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
// Cmd-F calls [[cocoaView window] toggleFullScreen:].
- (void)toggleFullScreen:(id)sender { [self.fullScreenWindow toggleFullScreen:sender]; }
@end

static IMP gSetContentSize, gSetContentAspectRatio, gUpdateUIInfoLocked, gViewFrame,
    gScreenFrame;
static NSSize gSize;
// QEMU 11 and later multiply the view's size by the backing scale factor
// to get the guest's pixels (QEMU_NOTCH_POINTS=1): propose points there.
static BOOL gPoints;
static __thread int gInUIInfo;
static QNOverlay* gOverlay;
static NSView* gView;
static BOOL gStarted;

// Sends one QMP command over the socket at path and waits for its answer.
// Blocks: call it off the main thread.
static BOOL QMPCommand(const char* path, const char* command) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0)
        return NO;
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    strlcpy(address.sun_path, path, sizeof(address.sun_path));
    BOOL sent = NO;
    if (connect(fd, (struct sockaddr*)&address, sizeof(address)) == 0) {
        char commands[256];
        snprintf(commands, sizeof(commands),
            "{\"execute\":\"qmp_capabilities\"}\n{\"execute\":\"%s\"}\n", command);
        sent = write(fd, commands, strlen(commands)) == (ssize_t)strlen(commands);
        char reply[512];
        // greeting, capabilities and the command each answer one line
        for (int lines = 0; sent && lines < 3;) {
            ssize_t n = read(fd, reply, sizeof(reply));
            if (n <= 0)
                break;
            for (ssize_t i = 0; i < n; i++)
                lines += reply[i] == '\n';
        }
    }
    close(fd);
    return sent;
}

// Starts a guest QEMU was told to hold (-S): QMP capabilities, then "cont".
static void StartGuest(void) {
    if (gStarted)
        return;
    gStarted = YES;
    const char* path = getenv("QEMU_NOTCH_QMP");
    if (path == NULL || path[0] == '\0')
        return;
    NSString* socketPath = [NSString stringWithUTF8String:path];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // EnterOverlay() just resized the view/window and called Refresh(),
        // but that only *asks* QEMU's Cocoa UI thread to apply the new
        // size and re-negotiate the virtio-gpu scanout's EDID-reported
        // geometry -- it does not wait for that to actually finish. Only
        // once it has is a brand-new guest that starts executing this
        // instant guaranteed to see the same panel size it would at any
        // later point. Sending "cont" immediately raced that: confirmed
        // (a real MacBook Air, 2560x1664) crashing app_server with a
        // segfault in memcpy during its very first desktop paint
        // (Desktop::Init() -> HWInterface::_CopyToFront()) -- and
        // confirmed fixed by isolating this exact gap: skipping only the
        // -S hold (so the guest ran from power-on, never racing a resize
        // in flight) booted cleanly every time at the same resolution,
        // with the EDID override from EnterOverlay() still fully active.
        // A short, fixed wait here is simpler than plumbing a real
        // completion callback through QEMU's own Cocoa resize path (which
        // this dylib has no hook into: the EDID/virtio-gpu renegotiation
        // happens on QEMU's own IO thread under its BQL, not synchronously
        // on this UI-thread call, and QEMU's Cocoa UI exposes no
        // notification for when that finishes), and costs nothing worth
        // noticing against the many seconds a boot already takes, or the
        // 30 s fallback already tolerated below. Still a guess, not a
        // signal -- QEMU_NOTCH_RESIZE_DELAY_MS overrides it without a
        // rebuild if a given Mac/QEMU version needs more margin, and the
        // actual elapsed time is logged so a future slow-Mac regression
        // shows up as a number instead of a silent crash.
        int delayMs = 300;
        const char* delayEnv = getenv("QEMU_NOTCH_RESIZE_DELAY_MS");
        if (delayEnv != NULL && delayEnv[0] != '\0') {
            int parsed = atoi(delayEnv);
            if (parsed > 0)
                delayMs = parsed;
        }
        struct timespec waitStart;
        clock_gettime(CLOCK_MONOTONIC, &waitStart);
        usleep((useconds_t)delayMs * 1000);
        struct timespec waitEnd;
        clock_gettime(CLOCK_MONOTONIC, &waitEnd);
        double waitedMs = (waitEnd.tv_sec - waitStart.tv_sec) * 1000.0
            + (waitEnd.tv_nsec - waitStart.tv_nsec) / 1e6;
        fprintf(stderr, "qemu-notch: waited %.1fms (requested %dms) before cont\n",
            waitedMs, delayMs);
        if (!QMPCommand(socketPath.UTF8String, "cont"))
            fprintf(stderr, "qemu-notch: could not start the guest over %s\n",
                socketPath.UTF8String);
    });
}

static BOOL IsOverlay(NSWindow* window) {
    return window != nil && window == gOverlay;
}

static NSRect ScreenFrame(NSWindow* window) {
    NSScreen* screen = window.screen ?: [NSScreen mainScreen];
    return screen.frame;
}

// QEMU's resizeWindow runs on every guest mode change and sizes the window to
// the guest; the overlay stays the size of the screen and the view scales.
// ---------------------------------------------------------------- displays
static BOOL gFollowDisplay;
static int gGuestScale = 1;
static CGDirectDisplayID gFirstDisplay;    // full screen's, when it was entered
static NSSize gFirstSize;                  // what was proposed there

// full screen across displays (see "Several displays" at the top)
static BOOL gSpanOff;                      // QEMU_NOTCH_DISPLAYS=1
static BOOL gSpanOn;                       // main thread
static NSSize gSpanSize;                   // RenkuOS's screen, pixels
static NSSize gSpanScreenFactor = {1, 1};  // as gSeamScreenFactor, for the overlay
static NSString* gSpanHint;                // on gSeamQueue: "displays ..." for renku_windows
static void SpanUpdate(void);
static void SpanStop(void);
static BOOL SpanShown(NSView* view);
static void SpanInvalidate(CGRect guest);
static void SetUpSpan(void);

static CGDirectDisplayID DisplayOf(NSScreen* screen) {
    return [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
}

// A display's own resolution: its native mode, or its largest
static NSSize NativePixels(NSScreen* screen) {
    NSNumber* number = screen.deviceDescription[@"NSScreenNumber"];
    if (number == nil)
        return NSZeroSize;
    CGDirectDisplayID display = number.unsignedIntValue;
    NSDictionary* options = @{ (__bridge NSString*)kCGDisplayShowDuplicateLowResolutionModes: @YES };
    CFArrayRef modes = CGDisplayCopyAllDisplayModes(display, (__bridge CFDictionaryRef)options);
    NSSize native = NSZeroSize, largest = NSZeroSize;
    for (CFIndex i = 0; modes != NULL && i < CFArrayGetCount(modes); i++) {
        CGDisplayModeRef mode = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
        NSSize size = NSMakeSize(CGDisplayModeGetPixelWidth(mode), CGDisplayModeGetPixelHeight(mode));
        if ((CGDisplayModeGetIOFlags(mode) & kDisplayModeNativeFlag) != 0
            && size.width * size.height > native.width * native.height)
            native = size;
        if (size.width * size.height > largest.width * largest.height)
            largest = size;
    }
    if (modes != NULL)
        CFRelease(modes);
    return native.width > 0 ? native : largest;
}

static void Refresh(NSView* view);

// Full screen on another display, or the display changed: its resolution
static void FollowDisplay(void) {
    if (!gFollowDisplay || gOverlay == nil)
        return;
    NSScreen* screen = gOverlay.fullScreenWindow.screen ?: gOverlay.screen;
    if (screen == nil)
        return;
    if (gFirstDisplay == 0) {
        gFirstDisplay = DisplayOf(screen);
        gFirstSize = gSize;
    }
    NSSize size = gFirstSize;
    if (DisplayOf(screen) != gFirstDisplay) {
        NSSize native = NativePixels(screen);
        if (native.width < 640 || native.height < 400)
            return;
        size = NSMakeSize(native.width * gGuestScale, native.height * gGuestScale);
    }
    if (!NSEqualRects(gOverlay.frame, screen.frame))
        [gOverlay setFrame:screen.frame display:YES];
    if (NSEqualSizes(size, gSize))
        return;
    fprintf(stderr, "qemu-notch: %s display; full screen proposes %.0fx%.0f pixels\n",
        DisplayOf(screen) == gFirstDisplay ? "back on the first" : "on another",
        size.width, size.height);
    gSize = size;
    Refresh(gView);
}

// Leaving full screen, QEMU's window gets its size from before back.
// QEMU's resizeWindow (zoom-to-fit) fits the window to a new shape of the
// guest's screen by shrinking it, and the guest (renku_resize) follows the
// window's size: full screen ending with the guest at the screen's shape --
// across displays a far wider one -- shrank the window, and the guest with it,
// each time, down to 640x480 pixels (a window of 267x200 points after a few
// rounds). So until the guest is at the window's shape again (15 s at most)
// the window keeps that size, and the guest is told it.
static NSWindow* gRestoreWindow;
static NSSize gWindowedSize, gRestoreSize;
static CFAbsoluteTime gRestoreUntil;

static NSSize ContentSize(NSWindow* window) {
    return [window contentRectForFrameRect:window.frame].size;
}

static BOOL Restoring(NSWindow* window, NSSize* size) {
    if (window == nil || window != gRestoreWindow)
        return NO;
    if (CFAbsoluteTimeGetCurrent() > gRestoreUntil
        || (window.styleMask & NSWindowStyleMaskFullScreen) != 0 || size->height <= 0
        || fabs(size->width / size->height - gRestoreSize.width / gRestoreSize.height) < 0.01) {
        gRestoreWindow = nil;           // the guest has the window's shape again
        return NO;
    }
    *size = gRestoreSize;
    return YES;
}

static void RestoreWindowed(NSWindow* window, NSView* view) {
    if (window == nil || gWindowedSize.width <= 0 || gWindowedSize.height <= 0
        || (window.styleMask & NSWindowStyleMaskFullScreen) != 0)
        return;
    gRestoreWindow = window;
    gRestoreSize = gWindowedSize;
    gRestoreUntil = CFAbsoluteTimeGetCurrent() + 15;
    if (!NSEqualSizes(ContentSize(window), gRestoreSize))
        ((void (*)(id, SEL, NSSize))gSetContentSize)(window, @selector(setContentSize:), gRestoreSize);
    Refresh(view);
    fprintf(stderr, "qemu-notch: out of full screen, the window back at %.0fx%.0f points\n",
        gRestoreSize.width, gRestoreSize.height);
}

static void SetContentSize(NSWindow* self, SEL _cmd, NSSize size) {
    if (IsOverlay(self)) {
        [self setFrame:ScreenFrame(self) display:YES];
        return;
    }
    Restoring(self, &size);
    ((void (*)(id, SEL, NSSize))gSetContentSize)(self, _cmd, size);
}

static void SetContentAspectRatio(NSWindow* self, SEL _cmd, NSSize ratio) {
    if (IsOverlay(self))
        ratio = NSZeroSize;
    ((void (*)(id, SEL, NSSize))gSetContentAspectRatio)(self, _cmd, ratio);
}

static void UpdateUIInfoLocked(NSView* self, SEL _cmd) {
    gInUIInfo++;
    ((void (*)(id, SEL))gUpdateUIInfoLocked)(self, _cmd);
    gInUIInfo--;
}

// Only while updateUIInfoLocked runs, and only in the overlay: drawing, layout
// and input see the real frames. The view (filling the screen) reads as the
// proposed size; the screen reads the same, so QEMU's
// width_mm = frame / screen * physical stays the panel's physical size.
// (seamless, below, proposes the screen's visible part for QEMU's window)
static NSWindow* gSeamHost;
static NSSize gSeamSize;
static NSSize gSeamScreenFactor = {1, 1};  // QEMU's screen frame, against the view's

static BOOL Proposing(NSWindow* window) {
    return gInUIInfo > 0 && ((gSize.width > 0 && IsOverlay(window))
        || (window != nil && window == gSeamHost && gSeamSize.width > 0));
}

static NSSize ProposedSize(NSWindow* window) {
    NSSize size = window != nil && window == gSeamHost ? gSeamSize
        : gSpanOn && IsOverlay(window) ? gSpanSize : gSize;
    if (!gPoints)
        return size;
    CGFloat scale = window.backingScaleFactor > 0 ? window.backingScaleFactor : 1;
    return NSMakeSize(size.width / scale, size.height / scale);
}

static NSRect ViewFrame(NSView* self, SEL _cmd) {
    NSRect frame = ((NSRect (*)(id, SEL))gViewFrame)(self, _cmd);
    if (Proposing(self.window))
        frame.size = ProposedSize(self.window);
    else if (gInUIInfo > 0) {
        // never under 640x480 pixels: the firmware's text console wants
        // 80x25 characters and stops for good on less (an ASSERT in
        // GraphicsConsoleDxe) -- a restart in seamless mode offered the
        // 599x400 QEMU's hidden window had shrunk to
        CGFloat scale = self.window.backingScaleFactor > 0 ? self.window.backingScaleFactor : 1;
        frame.size.width = MAX(frame.size.width, 640 / scale);
        frame.size.height = MAX(frame.size.height, 480 / scale);
    }
    return frame;
}

static NSRect ScreenFrameOverride(NSScreen* self, SEL _cmd) {
    NSRect frame = ((NSRect (*)(id, SEL))gScreenFrame)(self, _cmd);
    if (gOverlay != nil && Proposing(gOverlay) && self == gOverlay.screen) {
        frame.size = ProposedSize(gOverlay);
        // (across displays: the physical size of the full-screen one's
        // part stays that display's, and with it the pixel density)
        if (gSpanOn)
            frame.size = NSMakeSize(frame.size.width * gSpanScreenFactor.width,
                frame.size.height * gSpanScreenFactor.height);
    }
    else if (gSeamHost != nil && Proposing(gSeamHost) && self == gSeamHost.screen) {
        // RenkuOS's screen spans every display (seamless); the physical
        // size QEMU works out for it (view / screen * the panel's) keeps the
        // density of the densest display
        NSSize size = ProposedSize(gSeamHost);
        frame.size = NSMakeSize(size.width * gSeamScreenFactor.width,
            size.height * gSeamScreenFactor.height);
    }
    return frame;
}

// The size QEMU's view offers the guest, overridden while updateUIInfoLocked
// runs (full screen over the notch, seamless). Once.
static void InstallSizing(void) {
    static BOOL installed;
    if (installed)
        return;
    Class view = objc_getClass("QemuCocoaView");
    Method update = view ? class_getInstanceMethod(view, @selector(updateUIInfoLocked)) : NULL;
    if (update == NULL) {
        fprintf(stderr, "qemu-notch: no -[QemuCocoaView updateUIInfoLocked]\n");
        return;
    }
    installed = YES;
    gUpdateUIInfoLocked = method_setImplementation(update, (IMP)UpdateUIInfoLocked);
    // An override on QemuCocoaView alone, not on every NSView.
    Method frame = class_getInstanceMethod([NSView class], @selector(frame));
    gViewFrame = method_getImplementation(frame);
    class_addMethod(view, @selector(frame), (IMP)ViewFrame, method_getTypeEncoding(frame));
    gScreenFrame = method_setImplementation(
        class_getInstanceMethod([NSScreen class], @selector(frame)),
        (IMP)ScreenFrameOverride);
}

static void Refresh(NSView* view) {
    if ([view respondsToSelector:@selector(updateBounds)])
        [view performSelector:@selector(updateBounds)];
    if ([view respondsToSelector:@selector(updateUIInfo)])
        [view performSelector:@selector(updateUIInfo)];
}

static void EnterOverlay(NSWindow* full) {
    NSView* view = full.contentView;
    if (gOverlay != nil || view == nil || ![view isKindOfClass:objc_getClass("QemuCocoaView")])
        return;
    // (macOS's full screen: its size was taken when it began)
    if ((full.styleMask & NSWindowStyleMaskFullScreen) == 0)
        gWindowedSize = ContentSize(full);
    gRestoreWindow = nil;
    NSRect frame = ScreenFrame(full);
    QNOverlay* overlay = [[QNOverlay alloc]
        initWithContentRect:frame
                  styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    overlay.releasedWhenClosed = NO;
    overlay.fullScreenWindow = full;
    overlay.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary;
    overlay.level = NSMainMenuWindowLevel + 1;
    overlay.backgroundColor = NSColor.blackColor;
    overlay.hasShadow = NO;
    overlay.acceptsMouseMovedEvents = YES;
    gOverlay = overlay;
    gView = view;

    NSView* placeholder = [[NSView alloc] initWithFrame:view.frame];
    full.contentView = placeholder;
    overlay.contentView = view;
    [overlay setFrame:frame display:YES];
    [overlay makeKeyAndOrderFront:nil];
    [overlay makeFirstResponder:view];
    Refresh(view);
    if (gFirstDisplay == 0) {
        gFirstDisplay = DisplayOf(full.screen ?: overlay.screen);
        gFirstSize = gSize;
    }
    SpanUpdate();
    // the guest's first look at the display is the panel's size
    StartGuest();
}

static void LeaveOverlay(NSWindow* full) {
    if (gOverlay == nil)
        return;
    SpanStop();
    NSView* view = gView;
    QNOverlay* overlay = gOverlay;
    gOverlay = nil;
    gView = nil;
    overlay.contentView = [[NSView alloc] initWithFrame:NSZeroRect];
    [overlay orderOut:nil];
    full.contentView = view;
    [full makeKeyAndOrderFront:nil];
    [full makeFirstResponder:view];
    Refresh(view);
    // (macOS's full screen: once it has ended, NSWindowDidExitFullScreen)
    RestoreWindowed(full, view);
}

// See "Quitting" at the top.
static IMP gShouldTerminate;
static CFAbsoluteTime gPowerdownAt;

static NSApplicationTerminateReply ShouldTerminate(id self, SEL _cmd, NSApplication* sender) {
    const char* path = getenv("QEMU_GRACEFUL_QMP");
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (path != NULL && path[0] != '\0' && (gPowerdownAt == 0 || now - gPowerdownAt > 60)) {
        gPowerdownAt = now;
        NSString* socketPath = [NSString stringWithUTF8String:path];
        const char* mark = getenv("QEMU_SUSPEND_MARK");
        BOOL suspend = mark != NULL && mark[0] != '\0';
        if (suspend) {
            int fd = open(mark, O_WRONLY | O_CREAT | O_TRUNC, 0600);
            if (fd >= 0)
                close(fd);
            else
                suspend = NO;
        }
        const char* command = suspend ? "stop" : "system_powerdown";
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            if (!QMPCommand(socketPath.UTF8String, command))
                fprintf(stderr, "qemu-notch: could not ask for a shutdown over %s\n",
                    socketPath.UTF8String);
        });
        fprintf(stderr, suspend
            ? "qemu-notch: quit turned into saving the session; quit again to quit QEMU at once\n"
            : "qemu-notch: quit turned into a shutdown request; quit again to quit QEMU at once\n");
        NSString* suffix = suspend ? @" (saving)" : @" (shutting down)";
        for (NSWindow* window in NSApp.windows) {
            if ([window.contentView isKindOfClass:objc_getClass("QemuCocoaView")]
                && ![window.title hasSuffix:suffix])
                window.title = [window.title stringByAppendingString:suffix];
        }
        return NSTerminateCancel;
    }
    return ((NSApplicationTerminateReply (*)(id, SEL, NSApplication*))gShouldTerminate)(
        self, _cmd, sender);
}

// macOS naps an app it does not show (QEMU's Space in the background):
// timers coalesce and the main loop, where QEMU completes the emulated USB
// disk's I/O, can wait for seconds while the guest's clock runs on. That is
// how usb_disk's 10 s data timeout fired and BFS stopped the guest. Opt out
// of App Nap for as long as QEMU runs; idle system sleep is still allowed.
static id<NSObject> gNoNap;

// ---------------------------------------------------------------- dropping
static NSURL* gDropURL;
static NSURL* gDropStagingURL;
static NSURLSession* gDropSession;

static NSInteger DropStatus(NSMutableURLRequest* request, NSURL* file) {
    __block NSInteger status = 0;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    void (^finish)(NSData*, NSURLResponse*, NSError*) = ^(NSData* d, NSURLResponse* r, NSError* e) {
        if (e != nil)
            fprintf(stderr, "qemu-notch: %s %s: %s\n", request.HTTPMethod.UTF8String,
                request.URL.path.UTF8String, e.localizedDescription.UTF8String);
        status = [r isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse*)r).statusCode : 0;
        dispatch_semaphore_signal(done);
    };
    NSURLSessionTask* task = file != nil
        ? [gDropSession uploadTaskWithRequest:request fromFile:file completionHandler:finish]
        : [gDropSession dataTaskWithRequest:request completionHandler:finish];
    [task resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return status;
}

static NSURL* DropTarget(NSURL* folder, NSString* name, BOOL directory) {
    NSString* base = name.stringByDeletingPathExtension;
    NSString* ext = name.pathExtension;
    for (int i = 1; i < 1000; i++) {
        NSString* candidate = i == 1 ? name
            : ext.length > 0 && !directory ? [NSString stringWithFormat:@"%@ %d.%@", base, i, ext]
                                           : [NSString stringWithFormat:@"%@ %d", name, i];
        NSURL* url = [folder URLByAppendingPathComponent:candidate isDirectory:directory];
        NSMutableURLRequest* head = [NSMutableURLRequest requestWithURL:url];
        head.HTTPMethod = @"HEAD";
        NSInteger status = DropStatus(head, nil);
        if (status == 404)
            return url;
        if (status == 0 || status >= 500)
            return nil;
    }
    return nil;
}

static BOOL DropOne(NSURL* source, NSURL* folder, NSString** placed) {
    NSNumber* isDirectory = nil, *isLink = nil;
    [source getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:nil];
    [source getResourceValue:&isLink forKey:NSURLIsSymbolicLinkKey error:nil];
    if (isLink.boolValue)
        return YES;  // not followed, as the share does not follow them either
    NSURL* target = DropTarget(folder, source.lastPathComponent, isDirectory.boolValue);
    if (target == nil)
        return NO;
    if (placed != NULL)
        *placed = target.lastPathComponent;
    NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:target];
    if (!isDirectory.boolValue) {
        request.HTTPMethod = @"PUT";
        NSInteger status = DropStatus(request, source);
        return status >= 200 && status < 300;
    }
    request.HTTPMethod = @"MKCOL";
    NSInteger status = DropStatus(request, nil);
    if (status < 200 || status >= 300)
        return NO;
    BOOL ok = YES;
    NSArray<NSURL*>* children = [[NSFileManager defaultManager]
        contentsOfDirectoryAtURL:source includingPropertiesForKeys:@[NSURLIsDirectoryKey, NSURLIsSymbolicLinkKey]
                         options:0 error:nil];
    for (NSURL* child in children)
        ok = DropOne(child, target, NULL) && ok;
    return ok;
}

static NSDragOperation DraggingEntered(NSView* self, SEL _cmd, id<NSDraggingInfo> info) {
    return [info.draggingPasteboard canReadObjectForClasses:@[[NSURL class]]
                                                   options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}]
        ? NSDragOperationCopy : NSDragOperationNone;
}

static BOOL StatusOK(NSInteger status) {
    return status >= 200 && status < 300;
}

// Into the guest's staging folder, then a request to renku_drop; NO when
// the guest has no renku_drop (an image from before it), nothing uploaded.
static BOOL DropAt(NSArray<NSURL*>* files, double x, double y, BOOL* ok) {
    if (gDropStagingURL == nil)
        return NO;
    NSMutableURLRequest* ready = [NSMutableURLRequest
        requestWithURL:[gDropStagingURL URLByAppendingPathComponent:@".ready"]];
    ready.HTTPMethod = @"HEAD";
    if (!StatusOK(DropStatus(ready, nil)))
        return NO;

    NSString* name = [NSUUID UUID].UUIDString;
    NSURL* folder = [gDropStagingURL URLByAppendingPathComponent:name isDirectory:YES];
    NSMutableURLRequest* mkcol = [NSMutableURLRequest requestWithURL:folder];
    mkcol.HTTPMethod = @"MKCOL";
    if (!StatusOK(DropStatus(mkcol, nil)))
        return NO;
    NSMutableString* request = [NSMutableString stringWithFormat:@"renku-drop 1\n%.4f %.4f\n", x, y];
    *ok = YES;
    for (NSURL* file in files) {
        NSString* placed = nil;
        BOOL one = DropOne(file, folder, &placed);
        fprintf(stderr, "qemu-notch: dropped %s: %s\n", file.lastPathComponent.UTF8String,
            one ? "copied to the guest" : "failed");
        *ok = one && *ok;
        if (placed != nil && ![placed containsString:@"\n"])
            [request appendFormat:@"%@\n", placed];
    }
    [request appendString:@"end\n"];

    NSString* temp = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [name stringByAppendingString:@".drop"]];
    [request writeToFile:temp atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSURL* part = [gDropStagingURL URLByAppendingPathComponent:[name stringByAppendingString:@".part"]];
    NSMutableURLRequest* put = [NSMutableURLRequest requestWithURL:part];
    put.HTTPMethod = @"PUT";
    BOOL sent = StatusOK(DropStatus(put, [NSURL fileURLWithPath:temp]));
    [[NSFileManager defaultManager] removeItemAtPath:temp error:nil];
    if (sent) {
        NSMutableURLRequest* move = [NSMutableURLRequest requestWithURL:part];
        move.HTTPMethod = @"MOVE";
        [move setValue:[gDropStagingURL URLByAppendingPathComponent:
                [name stringByAppendingString:@".drop"]].absoluteString
            forHTTPHeaderField:@"Destination"];
        sent = StatusOK(DropStatus(move, nil));
    }
    if (!sent)
        *ok = NO;
    return YES;
}

static void DropFiles(NSArray<NSURL*>* files, double x, double y);

static BOOL PerformDragOperation(NSView* self, SEL _cmd, id<NSDraggingInfo> info) {
    NSArray<NSURL*>* files = [info.draggingPasteboard readObjectsForClasses:@[[NSURL class]]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (files.count == 0)
        return NO;
    // where, as fractions of the view, which shows the guest's whole screen
    NSPoint point = [self convertPoint:info.draggingLocation fromView:nil];
    NSRect bounds = self.bounds;
    // (across displays it shows a part: its bounds are that part's pixels)
    if (SpanShown(self))
        bounds = NSMakeRect(0, 0, gSpanSize.width, gSpanSize.height);
    double x = bounds.size.width > 0 ? point.x / bounds.size.width : -1;
    double y = bounds.size.height > 0 ? point.y / bounds.size.height : -1;
    if (!self.isFlipped && y >= 0)
        y = 1 - y;
    DropFiles(files, x, y);
    return YES;
}

// Copies files to the guest, at (x, y), fractions of its screen.
static void DropFiles(NSArray<NSURL*>* files, double x, double y) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL ok = YES;
        if (!DropAt(files, x, y, &ok)) {
            for (NSURL* file in files) {
                BOOL one = DropOne(file, gDropURL, NULL);
                fprintf(stderr, "qemu-notch: dropped %s: %s\n", file.lastPathComponent.UTF8String,
                    one ? "copied to the guest" : "failed");
                ok = one && ok;
            }
        }
        if (!ok)
            dispatch_async(dispatch_get_main_queue(), ^{ NSBeep(); });
    });
}

static void SetUpDropping(void) {
    const char* url = getenv("QEMU_DROP_URL");
    if (url == NULL || *url == '\0')
        return;
    gDropURL = [NSURL URLWithString:[NSString stringWithUTF8String:url]];
    const char* staging = getenv("QEMU_DROP_STAGING_URL");
    if (staging != NULL && *staging != '\0')
        gDropStagingURL = [NSURL URLWithString:[NSString stringWithUTF8String:staging]];
    Class view = objc_getClass("QemuCocoaView");
    if (gDropURL == nil || view == Nil)
        return;
    NSURLSessionConfiguration* config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 60;
    config.timeoutIntervalForResource = 24 * 3600;
    config.HTTPMaximumConnectionsPerHost = 1;
    gDropSession = [NSURLSession sessionWithConfiguration:config];
    class_addMethod(view, @selector(draggingEntered:), (IMP)DraggingEntered, "Q@:@");
    class_addMethod(view, @selector(draggingUpdated:), (IMP)DraggingEntered, "Q@:@");
    class_addMethod(view, @selector(performDragOperation:), (IMP)PerformDragOperation, "c@:@");
    [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowDidBecomeKeyNotification
                                                      object:nil queue:nil
                                                  usingBlock:^(NSNotification* note) {
        NSView* content = ((NSWindow*)note.object).contentView;
        if ([content isKindOfClass:view])
            [content registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    }];
}

// Memory RenkuOS gives back. Its virtio balloon driver (arm64-patch 0061)
// reports the memory it has no use for, and QEMU lets go of it with
// madvise(MADV_DONTNEED) -- which on macOS keeps the pages: memory the guest
// once touched stays the Mac's footprint for as long as QEMU runs. Neither
// MADV_FREE nor MADV_FREE_REUSABLE will do under hvf: the first frees
// nothing, and the second takes pages off the footprint that the guest then
// goes on using through the VM's own mapping without their coming back on
// it -- memory the kernel may take away under pressure while it is in use.
// What does what Linux's MADV_DONTNEED does (the range reads as zeros
// afterwards and costs nothing until touched): a fresh anonymous mapping
// over it. The VM maps guest memory on its own (hv_vm_map), so the range is
// taken out of that map first and mapped back after, at the guest
// addresses hv_vm_map/hv_vm_unmap, followed here, say it is at. The guest
// reported the range and does not touch it meanwhile (an access that came
// anyway would exit to QEMU, which carries it out on its own mapping).
// Anything but guest memory mapped into the VM is left to madvise as it was.
typedef struct {
    uintptr_t address;
    hv_ipa_t ipa;
    size_t size;
    hv_memory_flags_t flags;
    bool protectedSince;    // hv_vm_protect on it: left alone
} HvMapping;
static HvMapping gHvMappings[512];
static int gHvMappingCount;
static pthread_mutex_t gHvLock = PTHREAD_MUTEX_INITIALIZER;

static void ForgetHvRange(hv_ipa_t ipa, size_t size) {
    // what is left of each mapping outside [ipa, ipa + size)
    HvMapping kept[512];
    int count = 0;
    for (int i = 0; i < gHvMappingCount; i++) {
        HvMapping m = gHvMappings[i];
        hv_ipa_t end = m.ipa + m.size;
        if (end <= ipa || m.ipa >= ipa + size) {
            kept[count++] = m;
            continue;
        }
        if (m.ipa < ipa && count < 512) {
            HvMapping before = m;
            before.size = ipa - m.ipa;
            kept[count++] = before;
        }
        if (end > ipa + size && count < 512) {
            HvMapping after = m;
            after.ipa = ipa + size;
            after.address = m.address + (after.ipa - m.ipa);
            after.size = end - after.ipa;
            kept[count++] = after;
        }
    }
    memcpy(gHvMappings, kept, sizeof(HvMapping) * count);
    gHvMappingCount = count;
}

static hv_return_t RenkuHvVmMap(void* address, hv_ipa_t ipa, size_t size, hv_memory_flags_t flags) {
    hv_return_t result = hv_vm_map(address, ipa, size, flags);
    if (result == HV_SUCCESS) {
        pthread_mutex_lock(&gHvLock);
        ForgetHvRange(ipa, size);
        if (gHvMappingCount < 512) {
            gHvMappings[gHvMappingCount++] = (HvMapping){
                (uintptr_t)address, ipa, size, flags, false };
        }
        pthread_mutex_unlock(&gHvLock);
    }
    return result;
}

static hv_return_t RenkuHvVmUnmap(hv_ipa_t ipa, size_t size) {
    hv_return_t result = hv_vm_unmap(ipa, size);
    if (result == HV_SUCCESS) {
        pthread_mutex_lock(&gHvLock);
        ForgetHvRange(ipa, size);
        pthread_mutex_unlock(&gHvLock);
    }
    return result;
}

static hv_return_t RenkuHvVmProtect(hv_ipa_t ipa, size_t size, hv_memory_flags_t flags) {
    hv_return_t result = hv_vm_protect(ipa, size, flags);
    pthread_mutex_lock(&gHvLock);
    for (int i = 0; i < gHvMappingCount; i++) {
        if (gHvMappings[i].ipa < ipa + size && ipa < gHvMappings[i].ipa + gHvMappings[i].size)
            gHvMappings[i].protectedSince = true;
    }
    pthread_mutex_unlock(&gHvLock);
    return result;
}

static int RenkuMadvise(void* address, size_t length, int advice) {
    if (advice != MADV_DONTNEED)
        return madvise(address, length, advice);

    uintptr_t start = (uintptr_t)address;
    bool replaced = false;
    pthread_mutex_lock(&gHvLock);
    for (int i = 0; i < gHvMappingCount; i++) {
        HvMapping* m = &gHvMappings[i];
        if (m->protectedSince || start < m->address
            || start + length > m->address + m->size)
            continue;
        hv_ipa_t ipa = m->ipa + (start - m->address);
        if (hv_vm_unmap(ipa, length) != HV_SUCCESS)
            break;
        replaced = mmap(address, length, PROT_READ | PROT_WRITE,
            MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0) == address;
        if (hv_vm_map(address, ipa, length, m->flags) != HV_SUCCESS) {
            fprintf(stderr, "qemu-notch: could not map guest memory back at 0x%llx\n",
                (unsigned long long)ipa);
        }
        break;
    }
    pthread_mutex_unlock(&gHvLock);
    return replaced ? 0 : madvise(address, length, advice);
}

__attribute__((used, section("__DATA,__interpose")))
static const struct { const void* replacement; const void* replacee; } gInterposed[] = {
    { (const void*)RenkuMadvise, (const void*)madvise },
    { (const void*)RenkuHvVmMap, (const void*)hv_vm_map },
    { (const void*)RenkuHvVmUnmap, (const void*)hv_vm_unmap },
    { (const void*)RenkuHvVmProtect, (const void*)hv_vm_protect },
};

// Smooth scrolling. QEMU turns every scroll event into one whole wheel
// notch for the guest, and a trackpad sends dozens of small ones a second:
// the page jumped in big steps, faster than the fingers. With
// QEMU_SCROLL_PORT (run-qemu-renku-arm64.sh forwards it to the guest's
// renku_scroll, arm64-patch 0060), a trackpad's own amounts go there instead,
// as fractions of a notch (QEMU_SCROLL_POINTS points to one, 40 by default),
// and RenkuOS scrolls by them. A mouse wheel (no precise deltas) and an
// image without renku_scroll keep QEMU's notches.
//
// Gestures go the same way (arm64-patch 0069): a pinch is RenkuOS's zoom
// shortcut, Command and + or - (a step a quarter of a pinch), a smart zoom
// (two fingers tapped twice) Command-0, and a swipe between pages (three
// fingers, where System Settings > Trackpad leaves them to the app) the
// next or the previous workspace. An image without them ignores them.
static int gScrollPort;
static double gScrollPoints = 40;
static dispatch_queue_t gScrollQueue;
static int gScrollFd = -1;                 // on gScrollQueue only
static atomic_bool gScrollReady;
static CFAbsoluteTime gScrollTriedAt;      // main thread only
static IMP gHandleEvent;

static void ScrollConnect(void) {          // on gScrollQueue
    if (gScrollFd >= 0)
        return;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0)
        return;
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    struct sockaddr_in address = { .sin_len = sizeof(address), .sin_family = AF_INET,
        .sin_port = htons(gScrollPort), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    if (connect(fd, (struct sockaddr*)&address, sizeof(address)) != 0) {
        close(fd);
        return;
    }
    // QEMU's user network takes any connection at once, then closes it when
    // nothing in the guest takes it on (an image without renku_scroll):
    // ready only if it is still open a moment later. Nothing is ever sent
    // back, so readable means closed.
    struct pollfd p = { fd, POLLIN, 0 };
    if (poll(&p, 1, 300) != 0) {
        close(fd);
        return;
    }
    gScrollFd = fd;
    atomic_store(&gScrollReady, true);
}

static void ScrollSend(double dx, double dy) {
    dispatch_async(gScrollQueue, ^{
        if (gScrollFd < 0)
            return;
        char line[64];
        int length = snprintf(line, sizeof(line), "%.4f %.4f\n", dx, dy);
        if (send(gScrollFd, line, length, 0) != length) {
            close(gScrollFd);
            gScrollFd = -1;
            atomic_store(&gScrollReady, false);
        }
    });
}

static void ScrollSendLine(const char* text) {
    if (gScrollQueue == NULL)               // no renku_scroll port: no gestures
        return;
    if (!atomic_load(&gScrollReady)) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - gScrollTriedAt > 2) {
            gScrollTriedAt = now;
            dispatch_async(gScrollQueue, ^{ ScrollConnect(); });
        }
        return;
    }
    char* line = strdup(text);
    dispatch_async(gScrollQueue, ^{
        size_t length = strlen(line);
        if (gScrollFd >= 0 && send(gScrollFd, line, length, 0) != (ssize_t)length) {
            close(gScrollFd);
            gScrollFd = -1;
            atomic_store(&gScrollReady, false);
        }
        free(line);
    });
}

// --- gestures (see above)
static double gMagnify;                    // main thread: a pinch so far

static void GestureMagnify(NSEvent* event) {
    if (event.phase == NSEventPhaseBegan)
        gMagnify = 0;
    gMagnify += event.magnification;
    while (gMagnify >= 0.25) {
        ScrollSendLine("zoom in\n");
        gMagnify -= 0.25;
    }
    while (gMagnify <= -0.2) {
        ScrollSendLine("zoom out\n");
        gMagnify += 0.2;
    }
    if (event.phase == NSEventPhaseEnded || event.phase == NSEventPhaseCancelled)
        gMagnify = 0;
}

static void GestureSmartMagnify(NSEvent* event) {
    ScrollSendLine("zoom reset\n");
}

static void GestureSwipe(NSEvent* event) {
    // fingers to the left (deltaX 1) bring what is to the right: the next
    if (event.deltaX > 0)
        ScrollSendLine("workspace +1\n");
    else if (event.deltaX < 0)
        ScrollSendLine("workspace -1\n");
}

static void ViewMagnify(id self, SEL _cmd, NSEvent* event) { GestureMagnify(event); }
static void ViewSmartMagnify(id self, SEL _cmd, NSEvent* event) { GestureSmartMagnify(event); }
static void ViewSwipe(id self, SEL _cmd, NSEvent* event) { GestureSwipe(event); }

static bool HandleEvent(id self, SEL _cmd, NSEvent* event) {
    if (event.type == NSEventTypeScrollWheel && event.hasPreciseScrollingDeltas) {
        if (atomic_load(&gScrollReady)) {
            // natural scrolling is in the deltas already; RenkuOS scrolls
            // down for a positive delta, the Mac's content moves up for a
            // negative one
            double dx = -event.scrollingDeltaX / gScrollPoints;
            double dy = -event.scrollingDeltaY / gScrollPoints;
            if (dx != 0 || dy != 0)
                ScrollSend(dx == 0 ? 0 : dx, dy == 0 ? 0 : dy);   // no "-0"
            return true;
        }
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - gScrollTriedAt > 2) {
            gScrollTriedAt = now;
            dispatch_async(gScrollQueue, ^{ ScrollConnect(); });
        }
    }
    return ((bool (*)(id, SEL, NSEvent*))gHandleEvent)(self, _cmd, event);
}

static void SetUpScrolling(void) {
    const char* port = getenv("QEMU_SCROLL_PORT");
    if (port == NULL || atoi(port) <= 0)
        return;
    const char* points = getenv("QEMU_SCROLL_POINTS");
    if (points != NULL && atof(points) > 0)
        gScrollPoints = atof(points);
    Class view = objc_getClass("QemuCocoaView");
    Method handle = view ? class_getInstanceMethod(view, @selector(handleEvent:)) : NULL;
    if (handle == NULL) {
        fprintf(stderr, "qemu-notch: no -[QemuCocoaView handleEvent:], scrolling stays QEMU's\n");
        return;
    }
    gScrollPort = atoi(port);
    gScrollQueue = dispatch_queue_create("qemu-notch scroll", DISPATCH_QUEUE_SERIAL);
    gHandleEvent = method_setImplementation(handle, (IMP)HandleEvent);
    // gestures: QemuCocoaView leaves them to NSResponder, which passes them on
    const char* types = "v@:@";
    class_addMethod(view, @selector(magnifyWithEvent:), (IMP)ViewMagnify, types);
    class_addMethod(view, @selector(smartMagnifyWithEvent:), (IMP)ViewSmartMagnify, types);
    class_addMethod(view, @selector(swipeWithEvent:), (IMP)ViewSwipe, types);
}

// --- clipboard ------------------------------------------------------------
// RenkuOS's clipboard and the Mac's are one (arm64-patch 0065,
// renku_clipboard in the guest; "Clipboard" in run-qemu-renku-arm64.sh).
// QEMU_CLIPBOARD_PORT is 127.0.0.1's end of a hostfwd to the guest's port
// 2285. Both ways the same message, "clip <count>\n", then for each item
// "<MIME type> <length>\n" and its bytes: text/plain, text/rtf, image/png.
// NSPasteboard says nothing when it changes: its change count is looked at
// twice a second. What one side set is not sent back. Without a window too
// (--headless). QEMU_CLIPBOARD_PASTEBOARD names a pasteboard to use instead
// of the Mac's own, for a test.
static int gClipPort;
static NSPasteboard* gClipBoard;
static dispatch_queue_t gClipQueue;
static int gClipFd = -1;                   // on gClipQueue only
static NSInteger gClipSeen = -1;           // on gClipQueue only
static NSInteger gClipSet = -1;            // on gClipQueue only
static CFAbsoluteTime gClipTriedAt;        // on gClipQueue only
static dispatch_source_t gClipTimer;
static const size_t kClipMax = 64 * 1024 * 1024;
static const size_t kClipFilesMax = 256 * 1024 * 1024;
static NSString* const kClipFilesType = @"application/x-renku-files";

// --- files on the clipboard (arm64-patch 0079) --------------------------------
// Files copied in the Finder go to RenkuOS as one tar archive of them,
// application/x-renku-files, at most 256 MB in all; RenkuOS puts them on its
// clipboard as Tracker's own copy. Files copied in Tracker come the same way,
// unpacked into a folder of their own (QEMU_CLIPBOARD_DIR, or ~/Library/
// Caches/RenkuOS/Clipboard: the last copy only), whose files the pasteboard
// then holds, for the Finder's Paste.
static unsigned long long ClipSize(NSURL* url) {
    NSNumber* directory = nil;
    [url getResourceValue:&directory forKey:NSURLIsDirectoryKey error:nil];
    if (!directory.boolValue) {
        NSNumber* size = nil;
        [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
        return size.unsignedLongLongValue;
    }
    unsigned long long total = 0;
    NSDirectoryEnumerator* walk = [NSFileManager.defaultManager enumeratorAtURL:url
        includingPropertiesForKeys:@[ NSURLFileSizeKey ] options:0 errorHandler:nil];
    for (NSURL* file in walk) {
        NSNumber* size = nil;
        [file getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
        total += size.unsignedLongLongValue;
        if (total > kClipFilesMax)
            break;
    }
    return total;
}

static NSData* ClipTar(NSArray<NSURL*>* urls) {
    NSMutableArray<NSString*>* arguments = [NSMutableArray arrayWithObjects:@"-cf", @"-", nil];
    unsigned long long total = 0;
    for (NSURL* url in urls) {
        total += ClipSize(url);
        if (total > kClipFilesMax) {
            NSLog(@"qemu-notch: the copied files are more than %zu MB, RenkuOS gets their names only",
                  kClipFilesMax >> 20);
            return nil;
        }
        [arguments addObjectsFromArray:@[ @"-C", url.URLByDeletingLastPathComponent.path,
                                          url.lastPathComponent ]];
    }
    NSTask* task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/tar"];
    task.arguments = arguments;
    // no ._ files for the Finder's metadata
    NSMutableDictionary* environment = [NSProcessInfo.processInfo.environment mutableCopy];
    environment[@"COPYFILE_DISABLE"] = @"1";
    task.environment = environment;
    NSPipe* pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    if (![task launchAndReturnError:nil])
        return nil;
    NSData* data = [pipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    return task.terminationStatus == 0 && data.length <= kClipFilesMax ? data : nil;
}

static NSURL* ClipFolder(void) {
    const char* set = getenv("QEMU_CLIPBOARD_DIR");
    if (set != NULL && *set)
        return [NSURL fileURLWithPath:@(set) isDirectory:YES];
    NSURL* caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory
                                                         inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:@"RenkuOS/Clipboard" isDirectory:YES];
}

// a tar archive unpacked into folder (made), with what it holds; nil if not
static NSArray<NSURL*>* UntarInto(NSData* tar, NSURL* folder) {
    NSFileManager* files = NSFileManager.defaultManager;
    if (![files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil])
        return nil;
    NSTask* task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/tar"];
    // (bsdtar takes no "..", and no absolute path, from an archive)
    task.arguments = @[ @"-xf", @"-", @"-C", folder.path ];
    NSPipe* pipe = [NSPipe pipe];
    task.standardInput = pipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    if (![task launchAndReturnError:nil])
        return nil;
    [pipe.fileHandleForWriting writeData:tar error:nil];
    [pipe.fileHandleForWriting closeFile];
    [task waitUntilExit];
    if (task.terminationStatus != 0)
        return nil;
    NSArray<NSURL*>* placed = [files contentsOfDirectoryAtURL:folder includingPropertiesForKeys:nil
                                                      options:0 error:nil];
    return placed.count > 0 ? placed : nil;
}

static NSArray<NSURL*>* ClipUntar(NSData* tar) {
    NSURL* top = ClipFolder();
    [NSFileManager.defaultManager removeItemAtURL:top error:nil];
    return UntarInto(tar, [top URLByAppendingPathComponent:
        [NSString stringWithFormat:@"%.0f", CFAbsoluteTimeGetCurrent() * 1000] isDirectory:YES]);
}

static BOOL ClipSendAll(int fd, const void* data, size_t length) {
    const char* bytes = data;
    while (length > 0) {
        ssize_t sent = send(fd, bytes, length, 0);
        if (sent <= 0) {
            if (sent < 0 && errno == EINTR) continue;
            return NO;
        }
        bytes += sent;
        length -= sent;
    }
    return YES;
}

static void ClipClose(void) {              // on gClipQueue
    if (gClipFd >= 0) {
        shutdown(gClipFd, SHUT_RDWR);
        close(gClipFd);
    }
    gClipFd = -1;
}

// What the pasteboard holds, as the guest takes it.
static NSArray<NSArray*>* ClipItems(void) {
    NSMutableArray<NSArray*>* items = [NSMutableArray array];
    NSPasteboard* board = gClipBoard;
    NSArray<NSPasteboardType>* types = board.types;
    // files copied in the Finder: the files themselves, and their names
    if ([types containsObject:NSPasteboardTypeFileURL]) {
        NSArray<NSURL*>* urls = [board readObjectsForClasses:@[ NSURL.class ]
                                                     options:@{ NSPasteboardURLReadingFileURLsOnlyKey : @YES }];
        if (urls.count == 0)
            return items;
        NSData* tar = ClipTar(urls);
        if (tar != nil)
            [items addObject:@[ kClipFilesType, tar ]];
        NSMutableString* names = [NSMutableString string];
        for (NSURL* url in urls)
            [names appendFormat:@"%@\n", url.lastPathComponent];
        [items addObject:@[ @"text/plain", [names dataUsingEncoding:NSUTF8StringEncoding] ]];
        return items;
    }
    NSString* text = [board stringForType:NSPasteboardTypeString];
    if (text != nil) {
        [items addObject:@[ @"text/plain", [text dataUsingEncoding:NSUTF8StringEncoding] ]];
        NSData* rtf = [board dataForType:NSPasteboardTypeRTF];
        if (rtf.length > 0 && rtf.length < kClipMax)
            [items addObject:@[ @"text/rtf", rtf ]];
    }
    NSData* png = [board dataForType:NSPasteboardTypePNG];
    if (png == nil) {
        NSData* tiff = [board dataForType:NSPasteboardTypeTIFF];
        if (tiff != nil) {
            NSBitmapImageRep* image = [NSBitmapImageRep imageRepWithData:tiff];
            png = [image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        }
    }
    if (png.length > 0 && png.length < kClipMax)
        [items addObject:@[ @"image/png", png ]];
    return items;
}

static void ClipSend(void) {               // on gClipQueue
    if (gClipFd < 0)
        return;
    NSArray<NSArray*>* items;
    @autoreleasepool {
        items = ClipItems();
        if (items.count == 0)
            return;
        NSMutableData* out = [NSMutableData data];
        [out appendData:[[NSString stringWithFormat:@"clip %lu\n", (unsigned long)items.count]
                            dataUsingEncoding:NSUTF8StringEncoding]];
        for (NSArray* item in items) {
            NSData* data = item[1];
            [out appendData:[[NSString stringWithFormat:@"%@ %lu\n", item[0], (unsigned long)data.length]
                                dataUsingEncoding:NSUTF8StringEncoding]];
            [out appendData:data];
        }
        if (!ClipSendAll(gClipFd, out.bytes, out.length))
            ClipClose();
    }
}

static void ClipSet(NSDictionary<NSString*, NSData*>* items) {    // on gClipQueue
    @autoreleasepool {
        NSData* text = items[@"text/plain"];
        NSData* rtf = items[@"text/rtf"];
        NSData* png = items[@"image/png"];
        NSData* tar = items[kClipFilesType];
        NSArray<NSURL*>* files = tar != nil ? ClipUntar(tar) : nil;
        if (tar != nil && files == nil)
            NSLog(@"qemu-notch: RenkuOS's copied files could not be unpacked");
        NSPasteboard* board = gClipBoard;
        if (files != nil) {
            // the files alone: their paths in RenkuOS mean nothing here
            [board clearContents];
            [board writeObjects:files];
            gClipSet = board.changeCount;
            gClipSeen = gClipSet;
            return;
        }
        if (text == nil && png == nil)
            return;
        [board clearContents];
        if (text != nil) {
            NSString* string = [[NSString alloc] initWithData:text encoding:NSUTF8StringEncoding];
            if (string != nil)
                [board setString:string forType:NSPasteboardTypeString];
            if (rtf != nil)
                [board setData:rtf forType:NSPasteboardTypeRTF];
        }
        if (png != nil) {
            [board setData:png forType:NSPasteboardTypePNG];
            // (applications that take TIFF alone)
            NSBitmapImageRep* image = [NSBitmapImageRep imageRepWithData:png];
            NSData* tiff = image.TIFFRepresentation;
            if (tiff != nil)
                [board setData:tiff forType:NSPasteboardTypeTIFF];
        }
        gClipSet = board.changeCount;
        gClipSeen = gClipSet;
    }
}

static BOOL ClipReadLine(int fd, char* line, size_t size) {
    size_t length = 0;
    while (length + 1 < size) {
        char c;
        ssize_t got = recv(fd, &c, 1, 0);
        if (got <= 0) {
            if (got < 0 && errno == EINTR) continue;
            return NO;
        }
        if (c == '\n') {
            line[length] = 0;
            return YES;
        }
        line[length++] = c;
    }
    return NO;
}

static void ClipRead(int fd) {             // a thread of its own
    char line[300];
    while (ClipReadLine(fd, line, sizeof(line)) && strncmp(line, "clip ", 5) == 0) {
        int count = atoi(line + 5);
        if (count < 0 || count > 16)
            break;
        NSMutableDictionary<NSString*, NSData*>* items = [NSMutableDictionary dictionary];
        BOOL ok = YES;
        for (int i = 0; i < count && ok; i++) {
            char* space;
            if (!ClipReadLine(fd, line, sizeof(line)) || (space = strrchr(line, ' ')) == NULL) {
                ok = NO;
                break;
            }
            *space = 0;
            size_t length = strtoul(space + 1, NULL, 10);
            if (length > (strcmp(line, kClipFilesType.UTF8String) == 0 ? kClipFilesMax : kClipMax)) {
                ok = NO;
                break;
            }
            NSMutableData* data = [NSMutableData dataWithLength:length];
            size_t done = 0;
            while (done < length) {
                ssize_t got = recv(fd, (char*)data.mutableBytes + done, length - done, 0);
                if (got <= 0) {
                    if (got < 0 && errno == EINTR) continue;
                    ok = NO;
                    break;
                }
                done += got;
            }
            if (ok)
                items[[NSString stringWithUTF8String:line]] = data;
        }
        if (!ok)
            break;
        dispatch_async(gClipQueue, ^{ ClipSet(items); });
    }
    dispatch_async(gClipQueue, ^{
        if (gClipFd == fd)
            ClipClose();
    });
}

// --- input source -----------------------------------------------------------
// RenkuOS's keymap and Korean input follow the Mac's input source (arm64-patch
// 0072): when it changes, and when the clipboard's connection is made, an item
// of a clip message of its own, application/x-renku-input-source, lines of
// "keymap=<a keymap in RenkuOS's data/Keymaps>" and "hangul=<0|2|3>" (RENKU
// Apps' Korean input method off, or on with 2-beolsik or 3-beolsik final). An
// image from before 0072 ignores it: no text and no picture, no clipboard.
// QEMU_INPUT_SOURCE=0 sends nothing. Which RenkuOS keymap a Mac layout is:
// the Mac's own variant where RenkuOS has one (QEMU sends where a key is, and
// a Mac keyboard's keys are where the Mac layout has them).
static NSString* gInputLines;              // on gClipQueue: what to send
static NSString* gInputSent;               // on gClipQueue: what was sent on gClipFd

static NSString* InputSourceKeymap(NSString* layout) {
    static NSDictionary<NSString*, NSString*>* keymaps;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keymaps = @{
            @"US": @"US", @"ABC": @"US", @"USExtended": @"US", @"ABC-India": @"US",
            @"USInternational-PC": @"US-International", @"ABC-AZERTY": @"French (Mac)",
            @"ABC-QWERTZ": @"German (Mac)",
            @"British": @"United-Kingdom", @"British-PC": @"United-Kingdom",
            @"Irish": @"Irish", @"Canadian": @"US", @"Canadian-CSA": @"Canadian-French",
            @"French": @"French (Mac)", @"French-numerical": @"French (Mac)",
            @"French-PC": @"French", @"Swiss French": @"Swiss-French",
            @"German": @"German (Mac)", @"Austrian": @"German (Mac)",
            @"Swiss German": @"Swiss-German", @"Belgian": @"Belgian (point)",
            @"Dutch": @"Dutch", @"Spanish": @"Spanish", @"Spanish-ISO": @"Spanish",
            @"LatinAmerican": @"Latin-American", @"Italian": @"Italian",
            @"Italian-Pro": @"Italian", @"Portuguese": @"Portuguese",
            @"Brazilian": @"Brazilian (ABNT2)", @"Brazilian-ABNT2": @"Brazilian (ABNT2)",
            @"Brazilian-Pro": @"Brazilian (ABNT2)",
            @"Danish": @"Danish", @"Norwegian": @"Norwegian", @"Swedish": @"Swedish",
            @"Swedish-Pro": @"Swedish", @"Finnish": @"Swedish", @"Icelandic": @"Icelandic",
            @"Faroese": @"Faeroese", @"Estonian": @"Estonian", @"Lithuanian": @"Lithuanian",
            @"Polish": @"Polish (Typewriter)", @"PolishPro": @"Polish",
            @"Czech": @"Czech (Mac)", @"Czech-QWERTY": @"Czech", @"Slovak": @"Slovak",
            @"Slovak-QWERTY": @"Slovak", @"Hungarian": @"Hungarian",
            @"Hungarian-QWERTY": @"Hungarian", @"Romanian": @"Romanian",
            @"Romanian-Standard": @"Romanian", @"Slovenian": @"Slovene",
            @"Croatian": @"Slovene", @"Croatian-PC": @"Slovene",
            @"Serbian": @"Serbian (Cyrillic)", @"Serbian-Latin": @"Serbian (Latin)",
            @"Macedonian": @"Macedonian", @"Bulgarian": @"Bulgarian (Cyrillic)",
            @"Bulgarian-Phonetic": @"Bulgarian (Phonetic)", @"Albanian": @"Albanian",
            @"Greek": @"Greek", @"GreekPolytonic": @"Greek",
            @"Russian": @"Russian (Mac)", @"RussianWin": @"Russian",
            @"Russian-Phonetic": @"Russian (Yawert)", @"Ukrainian": @"Ukrainian (Mac)",
            @"Ukrainian-PC": @"Ukrainian", @"Byelorussian": @"Belarusian (Mac)",
            @"Kazakh": @"Kazakh", @"Turkish": @"Turkish (Type-F)",
            @"Turkish-QWERTY": @"Turkish (Type-Q)", @"Turkish-QWERTY-PC": @"Turkish (Type-Q)",
            @"Hebrew": @"Hebrew", @"Hebrew-QWERTY": @"Hebrew", @"Arabic": @"Arabic (102)",
            @"Arabic-PC": @"Arabic (102)", @"Thai": @"Thai (TIS-820.2538)",
            @"Thai-PattaChote": @"Thai (TIS-820.2538)",
            @"Dvorak": @"Dvorak", @"DVORAK-QWERTYCMD": @"Dvorak",
            @"Dvorak-Left": @"Dvorak", @"Dvorak-Right": @"Dvorak", @"Colemak": @"Colemak",
        };
    });
    return keymaps[layout];
}

// What RenkuOS is told for a Mac input source (its ID, and its mode's for an
// input method), or nil for one it has nothing for.
static NSString* InputSourceLines(NSString* source, NSString* mode) {
    if ([source hasPrefix:@"com.apple.inputmethod.Korean"]) {
        // 2-set and the romaja input type over 2-beolsik; 3-set (final),
        // 390 and 3-91 (3SetKorean is 3-beolsik final) over 3-beolsik
        NSString* both = [source stringByAppendingString:mode];
        BOOL three = [both containsString:@"3Set"] || [both containsString:@"390"]
            || [both containsString:@"391"];
        return [NSString stringWithFormat:@"keymap=US\nhangul=%d\n", three ? 3 : 2];
    }
    if ([source hasPrefix:@"com.apple.keylayout."]) {
        NSString* keymap = InputSourceKeymap([source substringFromIndex:20]);
        return keymap != nil ? [NSString stringWithFormat:@"keymap=%@\nhangul=0\n", keymap]
                             : @"hangul=0\n";
    }
    // Japanese, Chinese, ...: typed over a US layout; Korean mode off
    if ([source hasPrefix:@"com.apple.inputmethod."])
        return @"keymap=US\nhangul=0\n";
    return nil;
}

static void InputSend(void) {              // on gClipQueue
    if (gClipFd < 0 || gInputLines == nil || [gInputLines isEqual:gInputSent])
        return;
    NSData* data = [gInputLines dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData* out = [NSMutableData dataWithData:[[NSString stringWithFormat:
        @"clip 1\napplication/x-renku-input-source %lu\n", (unsigned long)data.length]
        dataUsingEncoding:NSUTF8StringEncoding]];
    [out appendData:data];
    if (ClipSendAll(gClipFd, out.bytes, out.length))
        gInputSent = gInputLines;
    else
        ClipClose();
}

// On the main thread (the Text Input Sources API wants it): the Mac's input
// source now, to RenkuOS. A test names one instead (the test hook).
static NSString* InputSourceChanged(NSString* source, NSString* mode) {
    if (source == nil) {
        TISInputSourceRef current = TISCopyCurrentKeyboardInputSource();
        if (current == NULL)
            return nil;
        source = (__bridge NSString*)TISGetInputSourceProperty(current, kTISPropertyInputSourceID);
        mode = (__bridge NSString*)TISGetInputSourceProperty(current, kTISPropertyInputModeID);
        source = [source copy];
        mode = [mode copy];
        CFRelease(current);
    }
    NSString* lines = InputSourceLines(source, mode ?: @"");
    if (lines != nil && gClipQueue != NULL)
        dispatch_async(gClipQueue, ^{
            gInputLines = lines;
            InputSend();
        });
    return lines;
}

static void SetUpInputSource(void) {
    const char* off = getenv("QEMU_INPUT_SOURCE");
    if (gClipQueue == NULL || (off != NULL && strcmp(off, "0") == 0))
        return;
    [[NSDistributedNotificationCenter defaultCenter]
        addObserverForName:(__bridge NSString*)kTISNotifySelectedKeyboardInputSourceChanged
                    object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification* note) { InputSourceChanged(nil, nil); }];
    dispatch_async(dispatch_get_main_queue(), ^{ InputSourceChanged(nil, nil); });
}

static void ClipTick(void);

static void ClipConnect(void) {            // on gClipQueue
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (gClipFd >= 0 || now - gClipTriedAt < 2)
        return;
    gClipTriedAt = now;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0)
        return;
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    struct sockaddr_in address = { .sin_len = sizeof(address), .sin_family = AF_INET,
        .sin_port = htons(gClipPort), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    if (connect(fd, (struct sockaddr*)&address, sizeof(address)) != 0) {
        close(fd);
        return;
    }
    // QEMU's user network takes any connection, then closes it when nothing
    // in the guest takes it on: connected only if it is still open a moment
    // later (RenkuOS may send its clipboard at once: that is no close)
    struct pollfd p = { fd, POLLIN, 0 };
    char peek;
    if (poll(&p, 1, 300) != 0 && recv(fd, &peek, 1, MSG_PEEK | MSG_DONTWAIT) <= 0) {
        close(fd);
        return;
    }
    gClipFd = fd;
    gInputSent = nil;
    [NSThread detachNewThreadWithBlock:^{ ClipRead(fd); }];
    InputSend();
    // The Mac's clipboard goes over first when it changed since the last
    // connection (always on the first): not when RenkuOS was started again
    // or resumed with nothing new here, whose own clipboard is the newer.
    ClipTick();
}

static void ClipTick(void) {               // on gClipQueue
    if (gClipFd < 0) {
        ClipConnect();
        return;
    }
    NSInteger count = gClipBoard.changeCount;
    if (count == gClipSeen)
        return;
    gClipSeen = count;
    if (count != gClipSet)
        ClipSend();
}

static void SetUpClipboard(void) {
    const char* port = getenv("QEMU_CLIPBOARD_PORT");
    if (port == NULL || atoi(port) <= 0)
        return;
    gClipPort = atoi(port);
    const char* name = getenv("QEMU_CLIPBOARD_PASTEBOARD");
    gClipBoard = name != NULL && *name != 0
        ? [NSPasteboard pasteboardWithName:[NSString stringWithUTF8String:name]]
        : [NSPasteboard generalPasteboard];
    gClipQueue = dispatch_queue_create("qemu-notch clipboard", DISPATCH_QUEUE_SERIAL);
    gClipTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gClipQueue);
    dispatch_source_set_timer(gClipTimer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
        NSEC_PER_SEC / 2, NSEC_PER_SEC / 10);
    dispatch_source_set_event_handler(gClipTimer, ^{ ClipTick(); });
    dispatch_resume(gClipTimer);
}

// --- seamless ---------------------------------------------------------------
// Each of RenkuOS's windows a window of the Mac's own, next to the Mac's
// windows, RenkuOS's tab and border included (QEMU_SEAMLESS_PORT; View >
// Seamless, Control-Command-S; run-qemu-renku-arm64.sh --seamless).
//
// renku_windows in the guest (arm64-patch 0067) says, over a hostfwd to its
// port 2286, where the current workspace's windows are, the frontmost first:
// each one's frame and the rectangles of its tab and border, in the guest's
// pixels. Here each becomes a borderless NSWindow of that shape, showing that
// part of the guest's screen -- QEMU's own picture of it (QemuCocoaView's
// pixman image, without a copy) -- and stacked as RenkuOS stacks them. QEMU's
// window steps aside (ordered out), its view proposing the screen's visible
// part (below the menu bar, beside the Dock) as the guest's size, so that a
// pixel of RenkuOS is a pixel of the Mac and RenkuOS's (0,0) is the visible
// part's top left corner.
//
// What is done to these windows goes to the guest as QEMU's own input
// would, through QMP's input-send-event on a monitor of its own
// (QEMU_SEAMLESS_QMP; the launcher's stays free): the pointer as absolute
// coordinates, buttons, keys (Command as Alt and Option as the Windows key
// with QEMU_SEAMLESS_SWAP_CMD=1, as swap-opt-cmd does), trackpad scrolling
// through renku_scroll as in the window. RenkuOS moves, raises and focuses
// its windows itself; the Mac's follow. Files dropped on one go where it
// shows (renku_drop, as in the window). Leaving seamless puts QEMU's window
// back. QEMU_SEAMLESS=1 enters it once renku_windows first answers.
//
// Where other RenkuOS windows cover part of one, the screen shows theirs
// there, but on the Mac a Mac window may be between them, one may be moved,
// and Mission Control shows it whole. renku_windows (0095) marks such a
// window "covered" and, asked "pixels <token>", has it drawn whole, as a
// PNG of its contents; that covers the part of it others cover here, while
// the guest still says it is covered (QEMU_SEAMLESS_PIXELS=0: not asked).
static int gSeamPort;
static const char* gSeamQMPPath;
static BOOL gSeamSwap;
static BOOL gSeamWanted;                   // QEMU_SEAMLESS=1, until entered once
static BOOL gSeamOn;                       // main thread
static NSView* gSeamView;                  // QemuCocoaView
static NSRect gSeamVisible;                // the screen's visible part, points
static CGFloat gSeamHostAlpha;
static NSWindowCollectionBehavior gSeamHostBehavior;
static NSMutableDictionary<NSNumber*, NSWindow*>* gSeamWindows;
static NSArray* gSeamLast;                 // the last snapshot's windows
static int gSeamScreenW, gSeamScreenH;     // the guest's screen, pixels
static dispatch_queue_t gSeamQueue;        // the connection to renku_windows
static int gSeamFd = -1;                   // on gSeamQueue
static CGRect gSeamDirty;                  // main thread, guest pixels
static BOOL gSeamPaintPending;             // main thread
static Ivar gPixmanIvar;
static void* (*gPixmanData)(void*);
static int (*gPixmanWidth)(void*), (*gPixmanHeight)(void*), (*gPixmanStride)(void*);
static void* (*gPixmanRef)(void*);
static int (*gPixmanUnref)(void*);
static IMP gSetNeedsDisplayInRect;
// a covered window's own pixels (0095), main thread
static BOOL gSeamPixelsOff;                // QEMU_SEAMLESS_PIXELS=0
static BOOL gSeamPixels;                   // renku_windows marks covered windows
static BOOL gSeamPixelsDead;               // ... but answers no "pixels"
static int gSeamPixelsMisses;              // answers that did not come, in a row
static const CFAbsoluteTime kSeamPixelsInterval = 0.2;  // per window, at most
static const CFAbsoluteTime kSeamPixelsPatience = 10;   // for an answer

static void SeamApply(NSArray* windows, int screenW, int screenH);
static void SeamEnter(void);
static BOOL SeamCanEnter(void);
static void SeamLeave(void);
static NSRect gSeamHostFrame;              // QEMU's window before seamless

// QMP: one connection of its own, commands fire and forget; its answers are
// read and dropped.
static dispatch_queue_t gSeamQMPQueue;
static int gSeamQMPFd = -1;                // on gSeamQMPQueue

static void SeamGuestReset(void);

// QEMU's monitor for seamless mode: input events go in, and its events are
// read for one, RESET -- the guest restarting (the first boot's, 0046, for
// one). The guest's end of renku_windows' connection is gone then without a
// word, and slirp keeps the Mac's end open: nothing else would tell.
static void SeamQMPConnect(void) {         // on gSeamQMPQueue
    if (gSeamQMPPath == NULL || gSeamQMPFd >= 0)
        return;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0)
        return;
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    strlcpy(address.sun_path, gSeamQMPPath, sizeof(address.sun_path));
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    if (connect(fd, (struct sockaddr*)&address, sizeof(address)) != 0) {
        close(fd);
        return;
    }
    const char* hello = "{\"execute\":\"qmp_capabilities\"}\n";
    send(fd, hello, strlen(hello), 0);
    gSeamQMPFd = fd;
    [NSThread detachNewThreadWithBlock:^{
        FILE* in = fdopen(dup(fd), "r");
        char* line = NULL;
        size_t capacity = 0;
        while (in != NULL && getline(&line, &capacity, in) > 0) {
            if (strstr(line, "\"event\"") != NULL && strstr(line, "\"RESET\"") != NULL)
                dispatch_async(dispatch_get_main_queue(), ^{ SeamGuestReset(); });
        }
        free(line);
        if (in != NULL)
            fclose(in);
        dispatch_async(gSeamQMPQueue, ^{
            if (gSeamQMPFd == fd) {
                close(gSeamQMPFd);
                gSeamQMPFd = -1;
            }
        });
    }];
}

static void SeamQMPSend(NSString* command) {
    if (gSeamQMPPath == NULL)
        return;
    dispatch_async(gSeamQMPQueue, ^{
        SeamQMPConnect();
        if (gSeamQMPFd < 0)
            return;
        const char* text = command.UTF8String;
        size_t length = strlen(text);
        if (send(gSeamQMPFd, text, length, 0) != (ssize_t)length
            || send(gSeamQMPFd, "\n", 1, 0) != 1) {
            shutdown(gSeamQMPFd, SHUT_RDWR);
            close(gSeamQMPFd);
            gSeamQMPFd = -1;
        }
    });
}

static void SeamSendEvents(NSString* events) {
    SeamQMPSend([NSString stringWithFormat:
        @"{\"execute\":\"input-send-event\",\"arguments\":{\"events\":[%@]}}", events]);
}

// --- where things are

// A point of the Mac's screen in the guest's pixels.
static NSPoint SeamToGuest(NSPoint screen) {
    double fx = gSeamScreenW > 0 ? gSeamVisible.size.width / gSeamScreenW : 1;
    double fy = gSeamScreenH > 0 ? gSeamVisible.size.height / gSeamScreenH : 1;
    return NSMakePoint((screen.x - gSeamVisible.origin.x) / fx,
        (NSMaxY(gSeamVisible) - screen.y) / fy);
}

// A rectangle of the guest's pixels (left, top, right + 1, bottom + 1) on
// the Mac's screen.
static NSRect SeamToMac(CGRect guest) {
    double fx = gSeamScreenW > 0 ? gSeamVisible.size.width / gSeamScreenW : 1;
    double fy = gSeamScreenH > 0 ? gSeamVisible.size.height / gSeamScreenH : 1;
    return NSMakeRect(gSeamVisible.origin.x + guest.origin.x * fx,
        NSMaxY(gSeamVisible) - CGRectGetMaxY(guest) * fy,
        guest.size.width * fx, guest.size.height * fy);
}

static NSString* SeamPointerEvents(NSEvent* event) {
    NSPoint screen = event.window != nil
        ? [event.window convertPointToScreen:event.locationInWindow] : NSEvent.mouseLocation;
    NSPoint guest = SeamToGuest(screen);
    long x = gSeamScreenW > 1 ? lround(guest.x * 0x7fff / (gSeamScreenW - 1)) : 0;
    long y = gSeamScreenH > 1 ? lround(guest.y * 0x7fff / (gSeamScreenH - 1)) : 0;
    x = MAX(0, MIN(0x7fff, x));
    y = MAX(0, MIN(0x7fff, y));
    return [NSString stringWithFormat:
        @"{\"type\":\"abs\",\"data\":{\"axis\":\"x\",\"value\":%ld}},"
        @"{\"type\":\"abs\",\"data\":{\"axis\":\"y\",\"value\":%ld}}", x, y];
}

// --- keys: the Mac's virtual key codes as QEMU's qcodes
static const char* SeamQcode(unsigned short key) {
    static const char* const map[128] = {
        [0x00] = "a", [0x01] = "s", [0x02] = "d", [0x03] = "f", [0x04] = "h",
        [0x05] = "g", [0x06] = "z", [0x07] = "x", [0x08] = "c", [0x09] = "v",
        [0x0A] = "less", [0x0B] = "b", [0x0C] = "q", [0x0D] = "w", [0x0E] = "e",
        [0x0F] = "r", [0x10] = "y", [0x11] = "t", [0x12] = "1", [0x13] = "2",
        [0x14] = "3", [0x15] = "4", [0x16] = "6", [0x17] = "5", [0x18] = "equal",
        [0x19] = "9", [0x1A] = "7", [0x1B] = "minus", [0x1C] = "8", [0x1D] = "0",
        [0x1E] = "bracket_right", [0x1F] = "o", [0x20] = "u",
        [0x21] = "bracket_left", [0x22] = "i", [0x23] = "p", [0x24] = "ret",
        [0x25] = "l", [0x26] = "j", [0x27] = "apostrophe", [0x28] = "k",
        [0x29] = "semicolon", [0x2A] = "backslash", [0x2B] = "comma",
        [0x2C] = "slash", [0x2D] = "n", [0x2E] = "m", [0x2F] = "dot",
        [0x30] = "tab", [0x31] = "spc", [0x32] = "grave_accent",
        [0x33] = "backspace", [0x35] = "esc", [0x39] = "caps_lock",
        [0x40] = "f17", [0x41] = "kp_decimal", [0x43] = "kp_multiply",
        [0x45] = "kp_add", [0x47] = "num_lock", [0x4B] = "kp_divide",
        [0x4C] = "kp_enter", [0x4E] = "kp_subtract", [0x4F] = "f18",
        [0x50] = "f19", [0x51] = "kp_equals", [0x52] = "kp_0", [0x53] = "kp_1",
        [0x54] = "kp_2", [0x55] = "kp_3", [0x56] = "kp_4", [0x57] = "kp_5",
        [0x58] = "kp_6", [0x59] = "kp_7", [0x5A] = "f20", [0x5B] = "kp_8",
        [0x5C] = "kp_9", [0x5D] = "yen", [0x5E] = "ro", [0x5F] = "kp_comma",
        [0x60] = "f5", [0x61] = "f6", [0x62] = "f7", [0x63] = "f3", [0x64] = "f8",
        [0x65] = "f9", [0x66] = "lang2", [0x67] = "f11", [0x68] = "lang1",
        [0x69] = "f13", [0x6A] = "f16", [0x6B] = "f14", [0x6D] = "f10",
        [0x6E] = "menu", [0x6F] = "f12", [0x71] = "f15", [0x72] = "insert",
        [0x73] = "home", [0x74] = "pgup", [0x75] = "delete", [0x76] = "f4",
        [0x77] = "end", [0x78] = "f2", [0x79] = "pgdn", [0x7A] = "f1",
        [0x7B] = "left", [0x7C] = "right", [0x7D] = "down", [0x7E] = "up",
    };
    switch (key) {
        // Command and Option, as QEMU's swap-opt-cmd has them or not
        case 0x37: return gSeamSwap ? "alt" : "meta_l";
        case 0x36: return gSeamSwap ? "alt_r" : "meta_r";
        case 0x3A: return gSeamSwap ? "meta_l" : "alt";
        case 0x3D: return gSeamSwap ? "meta_r" : "alt_r";
        case 0x38: return "shift";
        case 0x3C: return "shift_r";
        case 0x3B: return "ctrl";
        case 0x3E: return "ctrl_r";
    }
    return key < 128 ? map[key] : NULL;
}

static void SeamKey(unsigned short key, BOOL down) {
    const char* qcode = SeamQcode(key);
    if (qcode == NULL)
        return;
    SeamSendEvents([NSString stringWithFormat:
        @"{\"type\":\"key\",\"data\":{\"down\":%s,\"key\":{\"type\":\"qcode\",\"data\":\"%s\"}}}",
        down ? "true" : "false", qcode]);
}

// --- the windows

@interface QNSeamWindow : NSWindow
@property int32_t token;
@property CGRect guestBounds;            // tab and border included
@property NSRect macFrame;               // where SeamApply put it, the Mac's points
@property CGRect guestContent;           // the contents only
// its own pixels where other RenkuOS windows cover it (0095)
@property BOOL covered;                  // as renku_windows says
@property (strong) NSArray<NSValue*>* coverRects;   // what is in front, guest pixels
@property (strong) id pixels;            // CGImageRef, the last "pixels" answer
@property (strong) CALayer* pixelsLayer;
@property BOOL pixelsAsked;              // an answer is due
@property BOOL pixelsWanted;             // it changed since it was asked
@property BOOL pixelsTimer;              // a later ask is on its way
@property BOOL pixelsOff;                // "unsupported": not asked again
@property int pixelsBusy;                // "busy" answers in a row
@property CFAbsoluteTime pixelsAskedAt;
@end
@implementation QNSeamWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
// where RenkuOS has it, as it is: not moved or cut to the screen, which
// would show RenkuOS's pixels out of shape
- (NSRect)constrainFrameRect:(NSRect)frame toScreen:(NSScreen*)screen { return frame; }
@end

static void SeamDragDown(void);
static void SeamDragMoved(NSView* view, NSEvent* event);
static void SeamDragUp(void);

@interface QNSeamView : NSView
@end
@implementation QNSeamView {
    NSUInteger _modifiers;
}
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent*)event { return YES; }
- (void)updateTrackingAreas {
    for (NSTrackingArea* area in self.trackingAreas)
        [self removeTrackingArea:area];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
        options:NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect
        owner:self userInfo:nil]];
    [super updateTrackingAreas];
}
- (void)pointer:(NSEvent*)event button:(const char*)button down:(BOOL)down {
    NSString* events = SeamPointerEvents(event);
    if (button != NULL)
        events = [events stringByAppendingFormat:
            @",{\"type\":\"btn\",\"data\":{\"down\":%s,\"button\":\"%s\"}}",
            down ? "true" : "false", button];
    SeamSendEvents(events);
}
- (void)mouseMoved:(NSEvent*)event { [self pointer:event button:NULL down:NO]; }
- (void)mouseDragged:(NSEvent*)event {
    [self pointer:event button:NULL down:NO];
    SeamDragMoved(self, event);
}
- (void)rightMouseDragged:(NSEvent*)event { [self pointer:event button:NULL down:NO]; }
- (void)otherMouseDragged:(NSEvent*)event { [self pointer:event button:NULL down:NO]; }
- (void)mouseDown:(NSEvent*)event {
    SeamDragDown();
    [self pointer:event button:"left" down:YES];
}
- (void)mouseUp:(NSEvent*)event {
    [self pointer:event button:"left" down:NO];
    SeamDragUp();
}
- (void)rightMouseDown:(NSEvent*)event { [self pointer:event button:"right" down:YES]; }
- (void)rightMouseUp:(NSEvent*)event { [self pointer:event button:"right" down:NO]; }
- (void)otherMouseDown:(NSEvent*)event { [self pointer:event button:"middle" down:YES]; }
- (void)otherMouseUp:(NSEvent*)event { [self pointer:event button:"middle" down:NO]; }
- (void)magnifyWithEvent:(NSEvent*)event {
    SeamSendEvents(SeamPointerEvents(event));
    GestureMagnify(event);
}
- (void)smartMagnifyWithEvent:(NSEvent*)event {
    SeamSendEvents(SeamPointerEvents(event));
    GestureSmartMagnify(event);
}
- (void)swipeWithEvent:(NSEvent*)event { GestureSwipe(event); }
- (void)scrollWheel:(NSEvent*)event {
    // the pointer first: the guest scrolls what is under it
    SeamSendEvents(SeamPointerEvents(event));
    if (event.hasPreciseScrollingDeltas && atomic_load(&gScrollReady)) {
        double dx = -event.scrollingDeltaX / gScrollPoints;
        double dy = -event.scrollingDeltaY / gScrollPoints;
        if (dx != 0 || dy != 0)
            ScrollSend(dx == 0 ? 0 : dx, dy == 0 ? 0 : dy);
        return;
    }
    double dy = event.scrollingDeltaY;
    if (dy == 0)
        return;
    const char* button = dy > 0 ? "wheel-up" : "wheel-down";
    SeamSendEvents([NSString stringWithFormat:
        @"{\"type\":\"btn\",\"data\":{\"down\":true,\"button\":\"%s\"}},"
        @"{\"type\":\"btn\",\"data\":{\"down\":false,\"button\":\"%s\"}}", button, button]);
}
- (void)keyDown:(NSEvent*)event {
    if (!event.isARepeat)       // RenkuOS repeats a held key itself
        SeamKey(event.keyCode, YES);
}
- (void)keyUp:(NSEvent*)event { SeamKey(event.keyCode, NO); }
- (BOOL)performKeyEquivalent:(NSEvent*)event {
    if (event.type != NSEventTypeKeyDown || self.window != NSApp.keyWindow)
        return NO;
    NSEventModifierFlags flags = event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    // Control-Command-S leaves seamless; every other Command combination
    // is RenkuOS's, not QEMU's menu's
    if (flags == (NSEventModifierFlagControl | NSEventModifierFlagCommand) && event.keyCode == 0x01) {
        dispatch_async(dispatch_get_main_queue(), ^{ SeamLeave(); });
        return YES;
    }
    [self keyDown:event];
    return YES;
}
- (void)flagsChanged:(NSEvent*)event {
    unsigned short key = event.keyCode;
    if (key == 0x39) {          // Caps Lock: a press each time it changes
        SeamKey(key, YES);
        SeamKey(key, NO);
        return;
    }
    // which side's key is down: the device-dependent bits
    static const struct { unsigned short key; NSUInteger bit; } sides[] = {
        { 0x38, 0x02 }, { 0x3C, 0x04 }, { 0x3B, 0x01 }, { 0x3E, 0x2000 },
        { 0x3A, 0x20 }, { 0x3D, 0x40 }, { 0x37, 0x08 }, { 0x36, 0x10 },
    };
    NSUInteger now = event.modifierFlags;
    for (size_t i = 0; i < sizeof(sides) / sizeof(sides[0]); i++) {
        if (sides[i].key != key)
            continue;
        BOOL down = (now & sides[i].bit) != 0;
        if (down != ((_modifiers & sides[i].bit) != 0))
            SeamKey(key, down);
    }
    _modifiers = now;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info {
    return DraggingEntered(self, _cmd, info);
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info {
    return DraggingEntered(self, _cmd, info);
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    NSArray<NSURL*>* files = [info.draggingPasteboard readObjectsForClasses:@[[NSURL class]]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (files.count == 0 || gSeamScreenW <= 0 || gSeamScreenH <= 0)
        return NO;
    NSPoint guest = SeamToGuest([self.window convertPointToScreen:info.draggingLocation]);
    DropFiles(files, guest.x / gSeamScreenW, guest.y / gSeamScreenH);
    return YES;
}
@end

// The guest's screen as QEMU has it: its pixman image, referenced.
static void* SeamImage(void) {
    if (gSeamView == nil || gPixmanIvar == NULL || gPixmanRef == NULL)
        return NULL;
    void* image = *(void**)((char*)(__bridge void*)gSeamView + ivar_getOffset(gPixmanIvar));
    return image != NULL ? gPixmanRef(image) : NULL;
}

static void SeamReleaseImage(void* info, const void* data, size_t size) {
    gPixmanUnref(info);
}

// Shows what the guest's screen has where the window is.
static void SeamPaintWindow(QNSeamWindow* window, void* image) {
    int width = gPixmanWidth(image), height = gPixmanHeight(image);
    int stride = gPixmanStride(image);
    // the guest's pixels to the image's (the same, unless it is resizing)
    double sx = gSeamScreenW > 0 ? (double)width / gSeamScreenW : 1;
    double sy = gSeamScreenH > 0 ? (double)height / gSeamScreenH : 1;
    CGRect bounds = window.guestBounds;
    CGRect crop = CGRectIntersection(CGRectIntegral(CGRectMake(bounds.origin.x * sx,
        bounds.origin.y * sy, bounds.size.width * sx, bounds.size.height * sy)),
        CGRectMake(0, 0, width, height));
    if (CGRectIsEmpty(crop))
        return;
    size_t x = crop.origin.x, y = crop.origin.y, w = crop.size.width, h = crop.size.height;
    char* data = (char*)gPixmanData(image) + y * stride + x * 4;
    CGDataProviderRef provider = CGDataProviderCreateWithData(gPixmanRef(image), data,
        (h - 1) * stride + w * 4, SeamReleaseImage);
    static CGColorSpaceRef space;
    if (space == NULL)
        space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef picture = CGImageCreate(w, h, 8, 32, stride, space,
        kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst, provider, NULL, NO,
        kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    if (picture == NULL)
        return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    window.contentView.layer.contents = (__bridge id)picture;
    [CATransaction commit];
    CGImageRelease(picture);
}

static void SeamPaint(void) {
    gSeamPaintPending = NO;
    CGRect dirty = gSeamDirty;
    gSeamDirty = CGRectNull;
    if (!gSeamOn || CGRectIsNull(dirty))
        return;
    void* image = SeamImage();
    if (image == NULL)
        return;
    for (QNSeamWindow* window in gSeamWindows.allValues) {
        if (CGRectIntersectsRect(window.guestBounds, dirty))
            SeamPaintWindow(window, image);
    }
    gPixmanUnref(image);
}

static void SeamWantPixels(QNSeamWindow* window);

// Whether what changed at \a guest may be the window's own: a part of its
// contents that is not under a window in front of it.
static BOOL SeamChangedOwn(QNSeamWindow* window, CGRect guest) {
    if (CGRectIsInfinite(guest))
        return YES;
    CGRect hit = CGRectIntersection(guest, window.guestContent);
    if (CGRectIsEmpty(hit))
        return NO;
    for (NSValue* front in window.coverRects) {
        if (CGRectContainsRect(front.rectValue, hit))
            return NO;              // a window in front of it changed
    }
    return YES;
}

static void SeamInvalidate(CGRect guest) {
    // A covered window's own pixels are asked again when what shows of it
    // changes: the window drew (and may have drawn under the others too).
    if (gSeamPixels && !gSeamPixelsOff && !gSeamPixelsDead) {
        for (QNSeamWindow* window in gSeamWindows.allValues) {
            if (window.covered && !window.pixelsOff && SeamChangedOwn(window, guest))
                SeamWantPixels(window);
        }
    }
    gSeamDirty = CGRectUnion(gSeamDirty, guest);
    if (gSeamPaintPending)
        return;
    gSeamPaintPending = YES;
    // at most 60 times a second
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 60),
        dispatch_get_main_queue(), ^{ SeamPaint(); });
}

// QEMU marks what changed in its view; while seamless, the windows over it
// are painted again. (The view's rectangle, in either orientation: a little
// more than changed is painted rather than less.)
static unsigned long gDamageCalls;         // main thread; for the test hook
static double gDamageArea;

static void SetNeedsDisplayInRect(NSView* self, SEL _cmd, NSRect rect) {
    ((void (*)(id, SEL, NSRect))gSetNeedsDisplayInRect)(self, _cmd, rect);
    gDamageCalls++;
    // (QEMU may mark more than the view: only what is in it counts)
    NSRect inside = NSIntersectionRect(rect, self.bounds);
    gDamageArea += inside.size.width * inside.size.height;
    if (SpanShown(self)) {
        // (bounds: the guest's pixels, bottom left origin)
        SpanInvalidate(CGRectInset(CGRectMake(rect.origin.x,
            gSpanSize.height - NSMaxY(rect), rect.size.width, rect.size.height), -2, -2));
        return;
    }
    if (!gSeamOn || self != gSeamView)
        return;
    // QEMU marks in its view's bounds, which it sizes to the guest's screen
    // (-updateBounds: the guest's pixels, not the view's points -- on a
    // Retina display the frame is half as big, and a change was painted
    // where twice its coordinates are, so what was typed did not show)
    NSRect bounds = self.bounds;
    if (bounds.size.width <= 0 || bounds.size.height <= 0 || gSeamScreenW <= 0) {
        SeamInvalidate(CGRectInfinite);
        return;
    }
    double fx = gSeamScreenW / bounds.size.width, fy = gSeamScreenH / bounds.size.height;
    CGRect down = CGRectMake(rect.origin.x * fx, rect.origin.y * fy,
        rect.size.width * fx, rect.size.height * fy);
    CGRect up = down;
    up.origin.y = gSeamScreenH - CGRectGetMaxY(down);
    SeamInvalidate(CGRectInset(CGRectUnion(down, up), -2, -2));
}

static QNSeamWindow* SeamWindowFor(int32_t token) {
    QNSeamWindow* window = (QNSeamWindow*)gSeamWindows[@(token)];
    if (window != nil)
        return window;
    window = [[QNSeamWindow alloc] initWithContentRect:NSMakeRect(0, 0, 10, 10)
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.token = token;
    window.releasedWhenClosed = NO;
    window.opaque = NO;
    window.backgroundColor = NSColor.clearColor;
    window.hasShadow = YES;
    window.acceptsMouseMovedEvents = YES;
    window.collectionBehavior = NSWindowCollectionBehaviorManaged
        | NSWindowCollectionBehaviorParticipatesInCycle;
    QNSeamView* view = [[QNSeamView alloc] initWithFrame:NSMakeRect(0, 0, 10, 10)];
    view.wantsLayer = YES;
    view.layer.contentsGravity = kCAGravityResize;
    view.layer.magnificationFilter = kCAFilterNearest;
    [view registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    window.contentView = view;
    gSeamWindows[@(token)] = window;
    return window;
}

// --- who the windows are: titles, the Dock's icon and menu
// Each window's title is its Mac window's (Mission Control, the Window
// menu); the Dock's icon is the icon of the RenkuOS application in front
// (and with it Cmd-Tab's), asked of renku_windows once an application;
// the Dock's menu lists RenkuOS's applications and their windows,
// minimized ones too, and brings the one chosen to the front.
static NSMutableDictionary<NSString*, id>* gSeamIcons;   // signature -> NSImage, or NSNull
static NSString* gSeamFrontApp;            // the signature whose icon the Dock shows

static void SeamSendLine(NSString* text) {
    NSData* data = [text dataUsingEncoding:NSUTF8StringEncoding];
    dispatch_async(gSeamQueue, ^{
        if (gSeamFd >= 0)
            send(gSeamFd, data.bytes, data.length, 0);
    });
}

static NSString* gSeamFrontName;           // that application's name

// The name in bold at the left of the Mac's menu bar (and the Dock's):
// QEMU's process name, qemu-system-aarch64, unless LaunchServices is told
// another -- SPI, as Chromium's base::mac::SetProcessName() uses it; left
// alone where it is not there.
static void SeamMenuBarName(NSString* name) {
    static CFTypeRef (*getASN)(void);
    static OSStatus (*setItem)(int, CFTypeRef, CFStringRef, CFStringRef, CFDictionaryRef*);
    static CFStringRef key;
    static NSString* original;
    static NSString* shown;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        getASN = dlsym(RTLD_DEFAULT, "_LSGetCurrentApplicationASN");
        setItem = dlsym(RTLD_DEFAULT, "_LSSetApplicationInformationItem");
        CFStringRef* k = dlsym(RTLD_DEFAULT, "_kLSDisplayNameKey");
        key = k != NULL ? *k : NULL;
        original = NSProcessInfo.processInfo.processName;
    });
    if (name.length == 0)
        name = original;
    if (getASN == NULL || setItem == NULL || key == NULL || name == nil
        || [name isEqual:shown])
        return;
    CFTypeRef asn = getASN();             // (not ours to release)
    if (asn == NULL || setItem(-2, asn, key, (__bridge CFStringRef)name, NULL) != noErr)
        return;
    shown = name;
    // the menu bar, drawn already, is laid out again with it
    NSMenu* menu = NSApp.mainMenu;
    if (menu != nil) {
        NSApp.mainMenu = nil;
        NSApp.mainMenu = menu;
    }
}

// What LaunchServices has as the name now, for the test hook ("-": unknown).
static NSString* SeamMenuBarNameNow(void) {
    CFTypeRef (*getASN)(void) = dlsym(RTLD_DEFAULT, "_LSGetCurrentApplicationASN");
    CFTypeRef (*copyItem)(int, CFTypeRef, CFStringRef) =
        dlsym(RTLD_DEFAULT, "_LSCopyApplicationInformationItem");
    CFStringRef* key = dlsym(RTLD_DEFAULT, "_kLSDisplayNameKey");
    CFTypeRef asn = getASN != NULL ? getASN() : NULL;
    if (asn == NULL || copyItem == NULL || key == NULL)
        return @"-";
    CFTypeRef value = copyItem(-2, asn, *key);
    NSString* name = value != NULL && CFGetTypeID(value) == CFStringGetTypeID()
        ? [(__bridge NSString*)value copy] : @"-";
    if (value != NULL)
        CFRelease(value);
    return name;
}

static void SeamShowIdentity(void) {
    id icon = gSeamFrontApp != nil ? gSeamIcons[gSeamFrontApp] : nil;
    NSImage* image = gSeamOn && [icon isKindOfClass:[NSImage class]] ? icon : nil;
    if (NSApp.applicationIconImage != image || image == nil) {
        NSApp.applicationIconImage = image;
        // (the Dock may not draw a tile again on its own while the app is
        // not in front)
        [NSApp.dockTile display];
    }
    // what the Dock shows, in the launcher's log (once a change)
    static NSString* said;
    NSString* now = !gSeamOn ? @"QEMU's"
        : gSeamFrontApp == nil ? @"QEMU's (no RenkuOS window has the focus)"
        : icon == nil ? [NSString stringWithFormat:@"QEMU's until %@'s icon comes", gSeamFrontApp]
        : image == nil ? [NSString stringWithFormat:@"QEMU's (%@ has no icon)", gSeamFrontApp]
        : [NSString stringWithFormat:@"%@'s (%.0fx%.0f)", gSeamFrontApp, image.size.width,
            image.size.height];
    if (![now isEqual:said]) {
        said = now;
        fprintf(stderr, "qemu-notch: Dock icon: %s\n", now.UTF8String);
    }
    SeamMenuBarName(gSeamOn ? gSeamFrontName : nil);
}

static void SeamFrontApp(NSString* signature) {
    if (signature.length == 0 || [signature isEqual:gSeamFrontApp])
        return;
    gSeamFrontApp = signature;
    if (gSeamIcons == nil)
        gSeamIcons = [NSMutableDictionary dictionary];
    if (gSeamIcons[signature] == nil) {
        gSeamIcons[signature] = [NSNull null];     // asked once
        SeamSendLine([NSString stringWithFormat:@"icon %@\n", signature]);
    }
    SeamShowIdentity();
}

static void SeamIconArrived(NSString* signature, NSData* png) {
    if (gSeamIcons == nil)
        gSeamIcons = [NSMutableDictionary dictionary];
    NSImage* image = png.length > 0 ? [[NSImage alloc] initWithData:png] : nil;
    gSeamIcons[signature] = image ?: [NSNull null];
    if ([signature isEqual:gSeamFrontApp])
        SeamShowIdentity();
}

// --- a covered window's own pixels (arm64-patch 0095) -----------------------
// A window renku_windows marks covered is asked for its pixels ("pixels
// <token>") when what shows of it changes, five times a second at most, one
// question at a time; the answer, a PNG of its contents, is shown over the
// parts windows in front of it cover in the guest (a layer of its own,
// masked to them), until it is not covered any more. The rest still comes
// from the guest's screen, as it changes. A PNG of another size than the
// contents now (it was resized) is not shown. "unsupported" (a BDirectWindow)
// stops the asking for that window; a renku_windows that does not answer at
// all, for that connection.

// Shows the window's last pixels where it is covered, or nothing.
static void SeamShowPixels(QNSeamWindow* window) {
    CGImageRef image = (__bridge CGImageRef)window.pixels;
    CGRect content = window.guestContent;
    CGRect bounds = window.guestBounds;
    NSSize size = window.contentView.bounds.size;
    BOOL show = gSeamOn && window.covered && image != NULL && bounds.size.width > 0
        && bounds.size.height > 0 && window.coverRects.count > 0
        && CGImageGetWidth(image) == (size_t)content.size.width
        && CGImageGetHeight(image) == (size_t)content.size.height;
    CALayer* layer = window.pixelsLayer;
    if (!show && layer == nil)
        return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (!show) {
        layer.hidden = YES;
        layer.contents = nil;
    } else {
        if (layer == nil) {
            layer = [CALayer layer];
            layer.contentsGravity = kCAGravityResize;
            layer.magnificationFilter = kCAFilterNearest;
            layer.mask = [CAShapeLayer layer];
            [window.contentView.layer addSublayer:layer];
            window.pixelsLayer = layer;
        }
        // (layers' origin is their bottom left)
        double fx = size.width / bounds.size.width, fy = size.height / bounds.size.height;
        CGRect frame = CGRectMake((content.origin.x - bounds.origin.x) * fx,
            (CGRectGetMaxY(bounds) - CGRectGetMaxY(content)) * fy,
            content.size.width * fx, content.size.height * fy);
        layer.frame = frame;
        CGMutablePathRef path = CGPathCreateMutable();
        for (NSValue* value in window.coverRects) {
            CGRect r = CGRectIntersection(value.rectValue, content);
            if (CGRectIsEmpty(r))
                continue;
            CGPathAddRect(path, NULL, CGRectMake((r.origin.x - content.origin.x) * fx,
                (CGRectGetMaxY(content) - CGRectGetMaxY(r)) * fy,
                r.size.width * fx, r.size.height * fy));
        }
        CAShapeLayer* mask = (CAShapeLayer*)layer.mask;
        mask.frame = CGRectMake(0, 0, frame.size.width, frame.size.height);
        mask.path = path;
        CGPathRelease(path);
        layer.contents = (__bridge id)image;
        layer.hidden = NO;
    }
    [CATransaction commit];
}

static void SeamAskPixels(QNSeamWindow* window) {
    window.pixelsWanted = NO;
    window.pixelsAsked = YES;
    CFAbsoluteTime at = CFAbsoluteTimeGetCurrent();
    window.pixelsAskedAt = at;
    SeamSendLine([NSString stringWithFormat:@"pixels %d\n", window.token]);
    // an answer that does not come (a renku_windows from before 0095 says
    // nothing to what it does not know; a connection that ended)
    __weak QNSeamWindow* weak = window;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSeamPixelsPatience * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            QNSeamWindow* late = weak;
            if (late == nil || !late.pixelsAsked || late.pixelsAskedAt != at)
                return;
            late.pixelsAsked = NO;
            if (++gSeamPixelsMisses >= 3) {
                gSeamPixelsDead = YES;
                fprintf(stderr, "qemu-notch: renku_windows answers no \"pixels\"\n");
                return;
            }
            if (late.pixelsWanted)
                SeamWantPixels(late);
        });
}

static void SeamWantPixels(QNSeamWindow* window) {
    if (!gSeamOn || !gSeamPixels || gSeamPixelsOff || gSeamPixelsDead || window.pixelsOff
            || !window.covered || gSeamWindows[@(window.token)] != window)
        return;
    window.pixelsWanted = YES;
    if (window.pixelsAsked || window.pixelsTimer)
        return;             // asked again once that is done
    CFAbsoluteTime wait = window.pixelsAskedAt + kSeamPixelsInterval - CFAbsoluteTimeGetCurrent();
    if (wait <= 0) {
        SeamAskPixels(window);
        return;
    }
    window.pixelsTimer = YES;
    __weak QNSeamWindow* weak = window;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            QNSeamWindow* later = weak;
            if (later == nil)
                return;
            later.pixelsTimer = NO;
            if (later.pixelsWanted)
                SeamWantPixels(later);
        });
}

// renku_windows' answer (\a image: +1, decoded on SeamRead's thread, or NULL)
static void SeamPixelsArrived(int32_t token, NSString* status, CGImageRef image) {
    gSeamPixelsMisses = 0;
    QNSeamWindow* window = (QNSeamWindow*)gSeamWindows[@(token)];
    if (window == nil) {
        if (image != NULL)
            CGImageRelease(image);
        return;
    }
    window.pixelsAsked = NO;
    if ([status isEqual:@"ok"] && image != NULL) {
        window.pixelsBusy = 0;
        if (window.covered) {
            window.pixels = (__bridge_transfer id)image;
            image = NULL;
            SeamShowPixels(window);
        }
    } else if ([status isEqual:@"unsupported"]) {
        window.pixelsOff = YES;
        window.pixels = nil;
        SeamShowPixels(window);
    } else if ([status isEqual:@"busy"] && window.pixels == nil && ++window.pixelsBusy < 3) {
        window.pixelsWanted = YES;      // none yet: once more, a little later
    }
    if (image != NULL)
        CGImageRelease(image);
    if (window.pixelsWanted)
        SeamWantPixels(window);
}

// A new connection, or none: no answer is due, and its renku_windows may
// answer what the last did not.
static void SeamPixelsReset(void) {
    gSeamPixels = NO;
    gSeamPixelsDead = NO;
    gSeamPixelsMisses = 0;
    for (QNSeamWindow* window in gSeamWindows.allValues) {
        window.pixelsAsked = NO;
        window.pixelsOff = NO;
        window.pixelsBusy = 0;
    }
}

// SeamRead's thread: the PNG's pixels as they are (no color matching: they
// are the guest's sRGB bytes, as the screen's are), +1.
static CGImageRef SeamDecodePixels(NSData* png) {
    if (png.length == 0)
        return NULL;
    NSBitmapImageRep* rep = [[NSBitmapImageRep alloc] initWithData:png];
    if (rep == nil || rep.pixelsWide <= 0 || rep.pixelsHigh <= 0)
        return NULL;
    static CGColorSpaceRef space;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); });
    size_t w = rep.pixelsWide, h = rep.pixelsHigh, row = rep.bytesPerRow;
    NSBitmapFormat format = rep.bitmapFormat;
    BOOL plain = !rep.isPlanar && rep.bitsPerSample == 8 && rep.bitmapData != NULL
        && (format & (NSBitmapFormatFloatingPointSamples | NSBitmapFormatSixteenBitLittleEndian
            | NSBitmapFormatThirtyTwoBitLittleEndian | NSBitmapFormatSixteenBitBigEndian
            | NSBitmapFormatThirtyTwoBitBigEndian)) == 0
        && row >= w * (size_t)(rep.bitsPerPixel / 8);
    CGImageAlphaInfo alpha = kCGImageAlphaNone;
    if (plain && rep.samplesPerPixel == 3 && rep.bitsPerPixel == 24)
        alpha = kCGImageAlphaNone;
    else if (plain && rep.samplesPerPixel == 3 && rep.bitsPerPixel == 32)
        alpha = (format & NSBitmapFormatAlphaFirst) ? kCGImageAlphaNoneSkipFirst
            : kCGImageAlphaNoneSkipLast;
    else if (plain && rep.samplesPerPixel == 4 && rep.bitsPerPixel == 32) {
        BOOL first = (format & NSBitmapFormatAlphaFirst) != 0;
        alpha = (format & NSBitmapFormatAlphaNonpremultiplied)
            ? (first ? kCGImageAlphaFirst : kCGImageAlphaLast)
            : (first ? kCGImageAlphaPremultipliedFirst : kCGImageAlphaPremultipliedLast);
    } else
        plain = NO;
    if (plain) {
        CFDataRef data = CFDataCreate(NULL, rep.bitmapData, row * h);
        CGDataProviderRef provider = data != NULL ? CGDataProviderCreateWithCFData(data) : NULL;
        if (data != NULL)
            CFRelease(data);
        if (provider == NULL)
            return NULL;
        CGImageRef image = CGImageCreate(w, h, 8, rep.bitsPerPixel, row, space,
            (CGBitmapInfo)alpha | kCGBitmapByteOrderDefault, provider, NULL, NO,
            kCGRenderingIntentDefault);
        CGDataProviderRelease(provider);
        return image;
    }
    // any other layout: drawn into one of the screen's
    CGImageRef source = rep.CGImage;
    CGContextRef context = source != NULL ? CGBitmapContextCreate(NULL, w, h, 8, 0, space,
        kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst) : NULL;
    if (context == NULL)
        return NULL;
    CGContextDrawImage(context, CGRectMake(0, 0, w, h), source);
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    return image;
}

// --- dragging files out (arm64-patch 0081) ----------------------------------
// A press in a seamless window that then leaves every one of them: "drag
// <x> <y>" puts renku_windows' unseen catcher under the pointer in RenkuOS;
// when what RenkuOS drags comes over it (Tracker's files), "dragged" says
// which, and a Mac drag of file promises starts in their place -- the guest's
// button let go -- so the Finder (or any app taking files) can take them.
// Dropped, each is fetched ("fetch <id> <path>", a tar archive) and unpacked
// where it was dropped.
static BOOL gSeamDragDown;                 // main thread: the left button, pressed in one
static BOOL gSeamDragOut;                  // main thread: "drag" sent for this press
static BOOL gSeamDragStarted;              // main thread: the Mac's drag began
static NSEvent* gSeamDragEvent;            // main thread: the last mouseDragged
static __weak NSView* gSeamDragView;
static CFAbsoluteTime gSeamDragSent;
static NSString* gSeamDragTestDir;         // a test's: the promises kept there, no session
static NSString* gSeamDragTestResult;
static NSCondition* gSeamFetchLock;
static NSMutableDictionary<NSNumber*, NSData*>* gSeamFetched;
static int gSeamFetchNext;
static NSOperationQueue* gSeamPromiseQueue;

// a file or folder of RenkuOS's as a tar archive (not on the main thread)
static NSData* SeamFetch(NSString* path) {
    if (gSeamFetchLock == nil)
        return nil;
    [gSeamFetchLock lock];
    int fetch = ++gSeamFetchNext;
    [gSeamFetchLock unlock];
    SeamSendLine([NSString stringWithFormat:@"fetch %d %@\n", fetch, path]);
    NSDate* until = [NSDate dateWithTimeIntervalSinceNow:600];
    NSData* tar = nil;
    [gSeamFetchLock lock];
    while ((tar = gSeamFetched[@(fetch)]) == nil && [gSeamFetchLock waitUntilDate:until])
        ;
    [gSeamFetched removeObjectForKey:@(fetch)];
    [gSeamFetchLock unlock];
    return tar.length > 0 ? tar : nil;
}

static void SeamFetchArrived(int fetch, NSData* tar) {     // SeamRead's thread
    [gSeamFetchLock lock];
    gSeamFetched[@(fetch)] = tar ?: [NSData data];
    [gSeamFetchLock broadcast];
    [gSeamFetchLock unlock];
}

// RenkuOS's path, fetched and put at destination; nil, or what went wrong
static NSError* SeamFetchInto(NSString* path, NSURL* destination) {
    NSData* tar = SeamFetch(path);
    NSURL* folder = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"renkuos-drag-%@", NSUUID.UUID.UUIDString]] isDirectory:YES];
    NSArray<NSURL*>* placed = tar != nil ? UntarInto(tar, folder) : nil;
    NSError* error = nil;
    if (placed.count != 1)
        error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadUnknownError
            userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:
                @"%@ could not be fetched from RenkuOS", path.lastPathComponent]}];
    else
        [NSFileManager.defaultManager moveItemAtURL:placed[0] toURL:destination error:&error];
    [NSFileManager.defaultManager removeItemAtURL:folder error:nil];
    return error;
}

@interface QNSeamPromises : NSObject <NSFilePromiseProviderDelegate, NSDraggingSource>
@end
@implementation QNSeamPromises
- (NSString*)filePromiseProvider:(NSFilePromiseProvider*)provider fileNameForType:(NSString*)type {
    return [provider.userInfo lastPathComponent];
}
- (void)filePromiseProvider:(NSFilePromiseProvider*)provider writePromiseToURL:(NSURL*)url
          completionHandler:(void (^)(NSError*))done {
    done(SeamFetchInto(provider.userInfo, url));
}
- (NSOperationQueue*)operationQueueForFilePromiseProvider:(NSFilePromiseProvider*)provider {
    return gSeamPromiseQueue;
}
- (NSDragOperation)draggingSession:(NSDraggingSession*)session
    sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    return context == NSDraggingContextOutsideApplication ? NSDragOperationCopy : NSDragOperationNone;
}
@end
static QNSeamPromises* gSeamPromises;

static void SeamDragReset(void) {
    if (gSeamDragOut)
        SeamSendLine(@"dragend\n");
    gSeamDragDown = gSeamDragOut = gSeamDragStarted = NO;
    gSeamDragEvent = nil;
}

static void SeamDragDown(void) {
    SeamDragReset();
    gSeamDragDown = YES;
}

static void SeamDragUp(void) {
    if (!gSeamDragStarted)
        SeamDragReset();
}

static void SeamDragMoved(NSView* view, NSEvent* event) {
    if (!gSeamDragDown || gSeamDragStarted || gSeamScreenW <= 0)
        return;
    gSeamDragEvent = event;
    gSeamDragView = view;
    NSPoint screen = [view.window convertPointToScreen:event.locationInWindow];
    for (NSWindow* window in gSeamWindows.allValues) {
        if (window.isVisible && NSPointInRect(screen, window.frame)) {
            // back over RenkuOS's windows: the catcher out of the way
            if (gSeamDragOut)
                SeamSendLine(@"dragend\n");
            gSeamDragOut = NO;
            return;
        }
    }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (gSeamDragOut && now - gSeamDragSent < 0.05)
        return;
    gSeamDragSent = now;
    NSPoint guest = SeamToGuest(screen);
    guest.x = MAX(0, MIN(gSeamScreenW - 1, guest.x));
    guest.y = MAX(0, MIN(gSeamScreenH - 1, guest.y));
    SeamSendLine([NSString stringWithFormat:@"drag %.0f %.0f\n", guest.x, guest.y]);
    gSeamDragOut = YES;
}

// "dragged": entries "d <path>" or "f <path>" (main thread)
static void SeamDragged(NSArray<NSString*>* entries) {
    if (!gSeamDragOut || gSeamDragStarted || !gSeamDragDown || entries.count == 0)
        return;
    gSeamDragStarted = YES;
    if (gSeamPromises == nil) {
        gSeamPromises = [QNSeamPromises new];
        gSeamPromiseQueue = [NSOperationQueue new];
        gSeamPromiseQueue.maxConcurrentOperationCount = 2;
    }
    NSView* view = gSeamDragView;
    NSEvent* event = gSeamDragEvent;
    NSString* testDir = gSeamDragTestDir;
    // RenkuOS's drag ends on the catcher, which does nothing with it
    SeamSendEvents(@"{\"type\":\"btn\",\"data\":{\"down\":false,\"button\":\"left\"}}");
    SeamSendLine(@"dragend\n");
    gSeamDragOut = NO;
    gSeamDragDown = NO;
    if (testDir != nil) {
        gSeamDragTestDir = nil;
        [gSeamPromiseQueue addOperationWithBlock:^{
            NSMutableArray* names = [NSMutableArray array];
            NSString* result = nil;
            for (NSString* entry in entries) {
                NSString* path = [entry substringFromIndex:2];
                NSError* error = SeamFetchInto(path, [NSURL fileURLWithPath:
                    [testDir stringByAppendingPathComponent:path.lastPathComponent]]);
                if (error != nil) {
                    result = [NSString stringWithFormat:@"no %@", error.localizedDescription];
                    break;
                }
                [names addObject:entry];
            }
            result = result ?: [@"ok " stringByAppendingString:[names componentsJoinedByString:@"|"]];
            dispatch_async(dispatch_get_main_queue(), ^{
                gSeamDragTestResult = result;
                gSeamDragStarted = NO;
            });
        }];
        return;
    }
    if (view == nil || event == nil) {
        gSeamDragStarted = NO;
        return;
    }
    NSPoint at = [view convertPoint:event.locationInWindow fromView:nil];
    NSMutableArray<NSDraggingItem*>* items = [NSMutableArray array];
    for (NSString* entry in entries) {
        BOOL folder = [entry hasPrefix:@"d "];
        NSString* path = [entry substringFromIndex:2];
        UTType* type = folder ? UTTypeFolder
            : ([UTType typeWithFilenameExtension:path.pathExtension] ?: UTTypeData);
        NSFilePromiseProvider* provider = [[NSFilePromiseProvider alloc]
            initWithFileType:type.identifier delegate:gSeamPromises];
        provider.userInfo = path;
        NSDraggingItem* item = [[NSDraggingItem alloc] initWithPasteboardWriter:provider];
        CGFloat shift = 6 * items.count;
        [item setDraggingFrame:NSMakeRect(at.x - 24 + shift, at.y - 24 - shift, 48, 48)
                      contents:[NSWorkspace.sharedWorkspace iconForContentType:type]];
        [items addObject:item];
    }
    NSDraggingSession* session = [view beginDraggingSessionWithItems:items event:event
                                                              source:gSeamPromises];
    session.animatesToStartingPositionsOnCancelOrFail = YES;
    gSeamDragStarted = NO;
}

// the test's "dragout": a press in the middle of a seamless window, then the
// pointer off to a place no seamless window covers, a step at a time
static NSString* SeamDragOutTest(int32_t token, NSString* dir) {
    QNSeamWindow* window = (QNSeamWindow*)gSeamWindows[@(token)];
    NSView* view = window.contentView;
    if (window == nil || view == nil)
        return @"no such window";
    NSPoint from = NSMakePoint(NSMidX(window.frame), NSMidY(window.frame));
    NSPoint to = NSZeroPoint;
    BOOL found = NO;
    for (int i = 1; i < 10 && !found; i++) {
        for (int j = 1; j < 10 && !found; j++) {
            NSPoint p = NSMakePoint(gSeamVisible.origin.x + gSeamVisible.size.width * i / 10,
                gSeamVisible.origin.y + gSeamVisible.size.height * j / 10);
            BOOL covered = NO;
            for (NSWindow* other in gSeamWindows.allValues)
                covered |= other.isVisible && NSPointInRect(p, NSInsetRect(other.frame, -40, -40));
            if (!covered) {
                to = p;
                found = YES;
            }
        }
    }
    if (!found)
        return @"no free place";
    gSeamDragTestDir = dir;
    gSeamDragTestResult = nil;
    NSEvent* (^event)(NSEventType, NSPoint) = ^(NSEventType type, NSPoint screen) {
        return [NSEvent mouseEventWithType:type location:[window convertPointFromScreen:screen]
            modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
            windowNumber:window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
    };
    [view mouseDown:event(NSEventTypeLeftMouseDown, from)];
    for (int step = 1; step <= 60; step++) {
        // ten steps there, then a little to and fro while RenkuOS answers
        double f = MIN(step, 10) / 10.0;
        NSPoint p = NSMakePoint(from.x + (to.x - from.x) * f + (step > 10 ? (step % 2) * 3 : 0),
            from.y + (to.y - from.y) * f);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(step * 0.3 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
                if (gSeamDragDown && !gSeamDragStarted)
                    [view mouseDragged:event(NSEventTypeLeftMouseDragged, p)];
            });
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(19 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            if (gSeamDragDown && !gSeamDragStarted) {
                [view mouseUp:event(NSEventTypeLeftMouseUp, to)];
                if (gSeamDragTestResult == nil)
                    gSeamDragTestResult = @"no RenkuOS said nothing was dragged";
            }
        });
    return @"ok";
}

// --- the Mac's menu bar (arm64-patch 0080) -----------------------------------
// In seamless mode the menu bar shows the menus of the RenkuOS window that has
// the focus: QEMU's own menus but its application menu and View (Seamless is
// there) are hidden, and the window's menu bar, as renku_windows reads it
// ("menus <token>"), goes between them; choosing an item chooses it in
// RenkuOS ("menu <token> <path>"). Asked again when the focus moves to
// another window, and after an item is chosen (what is enabled or marked may
// have changed). QEMU_SEAMLESS_MENUS=0 leaves QEMU's menus alone.
static int32_t gSeamMenuToken;             // main thread: the focus whose menus are asked for
static NSMutableArray<NSMenuItem*>* gSeamMenuItems;   // main thread: the guest's, in the menu bar
static NSMutableArray<NSMenuItem*>* gSeamMenuHidden;  // main thread: QEMU's own, hidden
static BOOL gSeamMenusOff;

@interface QNSeamMenuChooser : NSObject
@end
@implementation QNSeamMenuChooser
- (void)choose:(NSMenuItem*)item {
    NSArray* where = item.representedObject;
    SeamSendLine([NSString stringWithFormat:@"menu %@ %@\n", where[0], where[1]]);
    // what is enabled or marked now
    int32_t token = [where[0] intValue];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 3), dispatch_get_main_queue(), ^{
        if (gSeamMenuToken == token)
            SeamSendLine([NSString stringWithFormat:@"menus %d\n", token]);
    });
}
- (BOOL)validateMenuItem:(NSMenuItem*)item { return [item.representedObject[2] boolValue]; }
@end
static QNSeamMenuChooser* gSeamMenuChooser;

static void SeamMenusRestore(void) {
    NSMenu* bar = NSApp.mainMenu;
    for (NSMenuItem* item in gSeamMenuItems)
        if (item.menu == bar)
            [bar removeItem:item];
    [gSeamMenuItems removeAllObjects];
    for (NSMenuItem* item in gSeamMenuHidden)
        item.hidden = NO;
    [gSeamMenuHidden removeAllObjects];
}

// lines "<path>\t<flags>\t<label>", parents before their items
static void SeamMenusArrived(int32_t token, NSArray<NSString*>* lines) {
    if (!gSeamOn || gSeamMenusOff || token != gSeamMenuToken)
        return;
    NSMenu* bar = NSApp.mainMenu;
    if (bar == nil)
        return;
    SeamMenusRestore();
    if (lines.count == 0)
        return;                             // no menu bar: QEMU's stay
    if (gSeamMenuItems == nil) {
        gSeamMenuItems = [NSMutableArray array];
        gSeamMenuHidden = [NSMutableArray array];
        gSeamMenuChooser = [QNSeamMenuChooser new];
    }
    for (NSInteger i = 1; i < bar.numberOfItems; i++) {
        NSMenuItem* item = [bar itemAtIndex:i];
        if (!item.hidden && ![item.title isEqual:@"View"]) {
            item.hidden = YES;
            [gSeamMenuHidden addObject:item];
        }
    }
    NSMutableDictionary<NSString*, NSMenu*>* menus = [NSMutableDictionary dictionary];
    NSInteger at = 1;
    for (NSString* line in lines) {
        NSArray<NSString*>* fields = [line componentsSeparatedByString:@"\t"];
        if (fields.count < 3)
            continue;
        NSString* path = fields[0], *flags = fields[1], *label = fields[2];
        NSRange dot = [path rangeOfString:@"." options:NSBackwardsSearch];
        NSMenu* parent = dot.location == NSNotFound ? nil : menus[[path substringToIndex:dot.location]];
        if (dot.location != NSNotFound && parent == nil)
            continue;
        if ([flags isEqual:@"-"]) {
            [parent addItem:[NSMenuItem separatorItem]];
            continue;
        }
        BOOL enabled = [flags containsString:@"e"];
        NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:label action:nil keyEquivalent:@""];
        if ([flags containsString:@"s"] || parent == nil) {
            NSMenu* submenu = [[NSMenu alloc] initWithTitle:label];
            submenu.autoenablesItems = YES;
            item.submenu = submenu;
            menus[path] = submenu;
        } else {
            item.action = @selector(choose:);
            item.target = gSeamMenuChooser;
            item.representedObject = @[ @(token), path, @(enabled) ];
        }
        item.state = [flags containsString:@"m"] ? NSControlStateValueOn : NSControlStateValueOff;
        if (parent != nil)
            [parent addItem:item];
        else {
            [bar insertItem:item atIndex:at++];
            [gSeamMenuItems addObject:item];
        }
    }
}

// the focus moved (SeamApply): its window's menus
static void SeamMenusFollow(int32_t token) {
    if (gSeamMenusOff || token == gSeamMenuToken)
        return;
    gSeamMenuToken = token;
    if (token == 0)
        SeamMenusRestore();
    else
        SeamSendLine([NSString stringWithFormat:@"menus %d\n", token]);
}

@interface QNSeamDockTarget : NSObject
@end
@implementation QNSeamDockTarget
- (void)front:(NSMenuItem*)item {
    SeamSendLine([NSString stringWithFormat:@"front %ld\n", (long)item.tag]);
    [NSApp activateIgnoringOtherApps:YES];
}
@end
static QNSeamDockTarget* gSeamDockTarget;
static IMP gDockMenu;                      // QEMU's own, if it has one
static BOOL gDockMenuInstalled;

// QEMU's application delegate's Dock menu: RenkuOS's applications, then
// QEMU's own items (if it has any)
static NSMenu* DockMenu(id self, SEL _cmd, NSApplication* sender) {
    NSMenu* own = gDockMenu != NULL ? ((NSMenu* (*)(id, SEL, id))gDockMenu)(self, _cmd, sender) : nil;
    if (!gSeamOn || gSeamLast.count == 0)
        return own;
    if (gSeamDockTarget == nil)
        gSeamDockTarget = [QNSeamDockTarget new];
    NSMenu* menu = [[NSMenu alloc] initWithTitle:@""];
    NSMutableArray<NSString*>* apps = [NSMutableArray array];
    for (NSArray* entry in gSeamLast) {
        if (![apps containsObject:entry[4]])
            [apps addObject:entry[4]];
    }
    for (NSString* app in apps) {
        BOOL first = YES;
        for (NSArray* entry in gSeamLast) {
            if (![entry[4] isEqual:app])
                continue;
            if (first) {
                // the application: its frontmost window
                NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:
                    [entry[5] length] > 0 ? entry[5] : app action:@selector(front:) keyEquivalent:@""];
                item.target = gSeamDockTarget;
                item.tag = [entry[0] intValue];
                id icon = gSeamIcons[app];
                if ([icon isKindOfClass:[NSImage class]]) {
                    NSImage* small = [icon copy];
                    small.size = NSMakeSize(16, 16);
                    item.image = small;
                } else if (icon == nil) {
                    gSeamIcons[app] = [NSNull null];
                    SeamSendLine([NSString stringWithFormat:@"icon %@\n", app]);
                }
                [menu addItem:item];
                first = NO;
            }
            NSMenuItem* window = [[NSMenuItem alloc] initWithTitle:
                [entry[6] length] > 0 ? entry[6] : @"—" action:@selector(front:) keyEquivalent:@""];
            window.target = gSeamDockTarget;
            window.tag = [entry[0] intValue];
            window.indentationLevel = 1;
            // as the Mac's Window menu marks them: the key window, a minimized one
            window.state = [entry[7] boolValue] ? NSControlStateValueMixed
                : [entry[1] boolValue] ? NSControlStateValueOn : NSControlStateValueOff;
            [menu addItem:window];
        }
    }
    for (NSMenuItem* item in own.itemArray) {
        if (menu.numberOfItems > 0 && item == own.itemArray.firstObject)
            [menu addItem:[NSMenuItem separatorItem]];
        [own removeItem:item];
        [menu addItem:item];
    }
    return menu;
}

static void SetUpDockMenu(void) {
    id delegate = NSApp.delegate;
    if (delegate == nil || gDockMenuInstalled)
        return;
    gDockMenuInstalled = YES;
    Class cls = [delegate class];
    SEL selector = @selector(applicationDockMenu:);
    Method method = class_getInstanceMethod(cls, selector);
    if (method != NULL)
        gDockMenu = method_setImplementation(method, (IMP)DockMenu);
    else
        class_addMethod(cls, selector, (IMP)DockMenu, "@@:@");
}

// What renku_windows said: the windows, the frontmost first, each
// @[token, focus, frame (CGRect, guest pixels), @[decorator rects],
//   signature, application, title, minimized, covered (1, 0; -1: not said)].
static void SeamApply(NSArray* windows, int screenW, int screenH) {
    gSeamScreenW = screenW;
    gSeamScreenH = screenH;
    // (wanted until it is entered: QEMU's window may not be there yet)
    if (gSeamWanted && !gSeamOn && SeamCanEnter()) {
        gSeamLast = nil;
        SeamEnter();
        if (gSeamOn)
            gSeamWanted = NO;
    }
    gSeamLast = windows;
    if (!gSeamOn)
        return;

    NSMutableSet<NSNumber*>* seen = [NSMutableSet set];
    QNSeamWindow* above = nil;
    QNSeamWindow* focus = nil;
    BOOL active = NSApp.isActive;
    NSString* frontApp = nil;
    NSString* frontName = nil;
    // (renku_windows from 0095 on says which are covered, and answers "pixels")
    BOOL pixels = NO;
    for (NSArray* entry in windows)
        pixels |= entry.count > 8 && [entry[8] intValue] >= 0;
    gSeamPixels = pixels && !gSeamPixelsOff;
    NSMutableArray<NSValue*>* inFront = [NSMutableArray array];
    for (NSArray* entry in windows) {
        if ([entry[7] boolValue])
            continue;                       // minimized: the Dock menu's
        int32_t token = [entry[0] intValue];
        CGRect frame = [entry[2] rectValue];
        CGRect bounds = frame;
        for (NSValue* rect in entry[3])
            bounds = CGRectUnion(bounds, rect.rectValue);
        QNSeamWindow* window = SeamWindowFor(token);
        // what the windows in front of it cover of it
        NSMutableArray<NSValue*>* cover = [NSMutableArray array];
        for (NSValue* rect in inFront) {
            if (CGRectIntersectsRect(rect.rectValue, frame))
                [cover addObject:rect];
        }
        [inFront addObject:[NSValue valueWithRect:frame]];
        [inFront addObjectsFromArray:entry[3]];
        BOOL covered = gSeamPixels && entry.count > 8 && [entry[8] intValue] == 1;
        if (!covered)
            window.pixels = nil;            // seen whole again
        window.covered = covered;
        window.coverRects = cover;
        window.guestContent = frame;
        [seen addObject:@(token)];
        // placed again when it moved in RenkuOS, and also when the same
        // guest frame means another place on the Mac: RenkuOS's screen
        // took the Mac's size (entering seamless, a display change) or
        // the visible part changed (the Dock) -- a window that stays put
        // through that, such as one open before seamless (Welcome, the
        // first run's), kept the old scale's frame, many times too big
        NSRect mac = SeamToMac(bounds);
        BOOL moved = !CGRectEqualToRect(window.guestBounds, bounds)
            || !NSEqualRects(window.macFrame, mac);
        window.guestBounds = bounds;
        if (moved) {
            window.macFrame = mac;
            [window setFrame:mac display:NO];
            // the window's shape: its frame and its tab and border, nothing
            // around the tab
            CAShapeLayer* mask = [CAShapeLayer layer];
            CGMutablePathRef path = CGPathCreateMutable();
            double fx = mac.size.width / bounds.size.width;
            double fy = mac.size.height / bounds.size.height;
            NSMutableArray* parts = [NSMutableArray arrayWithObject:[NSValue valueWithRect:frame]];
            [parts addObjectsFromArray:entry[3]];
            for (NSValue* part in parts) {
                CGRect r = part.rectValue;
                // (the layer's origin is its bottom left)
                CGPathAddRect(path, NULL, CGRectMake((r.origin.x - bounds.origin.x) * fx,
                    (CGRectGetMaxY(bounds) - CGRectGetMaxY(r)) * fy,
                    r.size.width * fx, r.size.height * fy));
            }
            mask.path = path;
            CGPathRelease(path);
            window.contentView.layer.mask = mask;
            [window invalidateShadow];
        }
        SeamShowPixels(window);
        if (![window.title isEqual:entry[6]]) {
            window.title = entry[6];
            [NSApp changeWindowsItem:window title:entry[6] filename:NO];
        }
        if ([entry[1] boolValue]) {
            focus = window;
            frontApp = entry[4];
            frontName = entry[5];
        }
        // stacked as RenkuOS stacks them; the frontmost in front of the
        // Mac's other windows only while QEMU is the active app (or when it
        // is new)
        if (above != nil)
            [window orderWindow:NSWindowBelow relativeTo:above.windowNumber];
        else if (active || !window.isVisible)
            [window orderFront:nil];
        above = window;
    }
    for (NSNumber* token in gSeamWindows.allKeys) {
        if (![seen containsObject:token]) {
            [gSeamWindows[token] orderOut:nil];
            [gSeamWindows removeObjectForKey:token];
        }
    }
    if (focus != nil && active && !focus.isKeyWindow)
        [focus makeKeyWindow];
    if (frontName.length > 0 && ![frontName isEqual:gSeamFrontName]) {
        gSeamFrontName = frontName;
        SeamShowIdentity();
    }
    if (frontApp != nil)
        SeamFrontApp(frontApp);
    int32_t focusToken = 0;
    for (NSArray* entry in windows)
        if ([entry[1] boolValue] && ![entry[7] boolValue])
            focusToken = [entry[0] intValue];
    SeamMenusFollow(focusToken);
    SeamInvalidate(CGRectInfinite);
}

// --- renku_windows' connection
static void SeamRead(int fd) {             // a thread of its own
    dispatch_async(dispatch_get_main_queue(), ^{ SeamPixelsReset(); });
    FILE* in = fdopen(dup(fd), "r");
    char* line = NULL;
    size_t capacity = 0;
    while (in != NULL && getline(&line, &capacity, in) > 0) {
        char signature[256];
        size_t length;
        if (sscanf(line, "icon %255s %zu", signature, &length) == 2) {
            NSMutableData* png = [NSMutableData dataWithLength:length <= (4 << 20) ? length : 0];
            if (length > 0 && length <= (4 << 20) && fread(png.mutableBytes, 1, length, in) != length)
                break;
            NSString* name = @(signature);
            dispatch_async(dispatch_get_main_queue(), ^{ SeamIconArrived(name, png); });
            continue;
        }
        int pixelsToken;
        size_t pixelsLength;
        char pixelsStatus[16];
        if (sscanf(line, "pixels %d %zu %15s", &pixelsToken, &pixelsLength, pixelsStatus) == 3) {
            // (0095) a covered window's contents, a PNG; one too large is
            // read past
            const size_t most = 128u << 20;
            NSMutableData* png = [NSMutableData dataWithLength:pixelsLength <= most ? pixelsLength : 0];
            BOOL whole = YES;
            if (pixelsLength > most) {
                char skip[65536];
                for (size_t left = pixelsLength; left > 0 && whole;) {
                    size_t chunk = left < sizeof(skip) ? left : sizeof(skip);
                    whole = fread(skip, 1, chunk, in) == chunk;
                    left -= chunk;
                }
            } else if (pixelsLength > 0)
                whole = fread(png.mutableBytes, 1, pixelsLength, in) == pixelsLength;
            if (!whole)
                break;
            CGImageRef image = NULL;
            @autoreleasepool {
                image = SeamDecodePixels(png);
            }
            NSString* status = @(pixelsStatus);
            int32_t token = pixelsToken;
            dispatch_async(dispatch_get_main_queue(), ^{ SeamPixelsArrived(token, status, image); });
            continue;
        }
        int count, screenW, screenH;
        int fetch, dragCount;
        size_t fetchLength;
        if (sscanf(line, "file %d %zu", &fetch, &fetchLength) == 2) {
            NSMutableData* tar = [NSMutableData dataWithLength:fetchLength <= (256u << 20) ? fetchLength : 0];
            if (fetchLength > (256u << 20) || (fetchLength > 0
                    && fread(tar.mutableBytes, 1, fetchLength, in) != fetchLength)) {
                SeamFetchArrived(fetch, nil);
                break;
            }
            SeamFetchArrived(fetch, tar);
            continue;
        }
        if (sscanf(line, "dragged %d", &dragCount) == 1) {
            NSMutableArray<NSString*>* entries = [NSMutableArray array];
            for (int i = 0; i < dragCount && i < 256 && getline(&line, &capacity, in) > 0; i++) {
                NSString* text = [[NSString stringWithUTF8String:line]
                    stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
                if (text.length > 2 && ([text hasPrefix:@"d "] || [text hasPrefix:@"f "]))
                    [entries addObject:text];
            }
            dispatch_async(dispatch_get_main_queue(), ^{ SeamDragged(entries); });
            continue;
        }
        int menuToken, menuCount;
        if (sscanf(line, "menus %d %d", &menuToken, &menuCount) == 2) {
            NSMutableArray<NSString*>* lines = [NSMutableArray array];
            for (int i = 0; i < menuCount && i < 400 && getline(&line, &capacity, in) > 0; i++) {
                NSString* text = [[NSString stringWithUTF8String:line]
                    stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
                if (text != nil)
                    [lines addObject:text];
            }
            dispatch_async(dispatch_get_main_queue(), ^{ SeamMenusArrived(menuToken, lines); });
            continue;
        }
        if (sscanf(line, "windows %d %d %d", &count, &screenW, &screenH) != 3)
            continue;
        NSMutableArray* windows = [NSMutableArray array];
        for (int i = 0; i < count && getline(&line, &capacity, in) > 0; i++) {
            char* next = line;
            long token = strtol(next, &next, 10);
            long focus = strtol(next, &next, 10);
            long l = strtol(next, &next, 10), t = strtol(next, &next, 10);
            long r = strtol(next, &next, 10), b = strtol(next, &next, 10);
            long parts = strtol(next, &next, 10);
            NSMutableArray* rects = [NSMutableArray array];
            for (long j = 0; j < parts && j < 64; j++) {
                long rl = strtol(next, &next, 10), rt = strtol(next, &next, 10);
                long rr = strtol(next, &next, 10), rb = strtol(next, &next, 10);
                if (rr >= rl && rb >= rt)
                    [rects addObject:[NSValue valueWithRect:NSMakeRect(rl, rt, rr - rl + 1, rb - rt + 1)]];
            }
            if (r < l || b < t)
                continue;
            // then, after tabs: signature, application, title
            NSString* app = @"", *name = @"", *title = @"";
            int covered = -1;               // (0095) other windows cover it
            char* tab = strchr(next, '\t');
            if (tab != NULL) {
                NSArray* fields = [[[NSString stringWithUTF8String:tab + 1]
                    stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]
                    componentsSeparatedByString:@"\t"];
                if (fields.count >= 3) {
                    app = fields[0];
                    name = fields[1];
                    title = fields[2];
                }
                if (fields.count >= 4)
                    covered = [fields[3] isEqual:@"1"] ? 1 : 0;
            }
            [windows addObject:@[@(token), @((focus & 1) != 0),
                [NSValue valueWithRect:NSMakeRect(l, t, r - l + 1, b - t + 1)], rects,
                app ?: @"", name ?: @"", title ?: @"", @((focus & 2) != 0), @(covered)]];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ SeamApply(windows, screenW, screenH); });
    }
    free(line);
    if (in != NULL)
        fclose(in);
    dispatch_async(dispatch_get_main_queue(), ^{ SeamPixelsReset(); });
    dispatch_async(gSeamQueue, ^{
        if (gSeamFd == fd) {
            close(gSeamFd);
            gSeamFd = -1;
        }
    });
}

// The Mac's light or dark appearance, for RenkuOS's (0094): told to
// renku_windows on each connection and when the Mac switches, unless
// QEMU_FOLLOW_APPEARANCE=0. A renku_windows from before 0094 ignores it.
static BOOL gSeamAppearance = YES;

static NSString* SeamAppearanceLine(void) {
    // (tests/window-e2e.sh: what to say, without the Mac's own switched)
    const char* force = getenv("QEMU_APPEARANCE_FORCE");
    if (force != NULL && (strcmp(force, "dark") == 0 || strcmp(force, "light") == 0))
        return [NSString stringWithFormat:@"appearance %s\n", force];
    CFPreferencesAppSynchronize(kCFPreferencesAnyApplication);
    CFPropertyListRef style = CFPreferencesCopyAppValue(CFSTR("AppleInterfaceStyle"),
        kCFPreferencesAnyApplication);
    BOOL dark = style != NULL && CFGetTypeID(style) == CFStringGetTypeID()
        && CFStringCompare((CFStringRef)style, CFSTR("Dark"), kCFCompareCaseInsensitive)
            == kCFCompareEqualTo;
    if (style != NULL)
        CFRelease(style);
    return dark ? @"appearance dark\n" : @"appearance light\n";
}

static void SeamSendAppearance(int fd) {   // on gSeamQueue
    if (!gSeamAppearance || fd < 0)
        return;
    NSData* data = [SeamAppearanceLine() dataUsingEncoding:NSUTF8StringEncoding];
    send(fd, data.bytes, data.length, 0);
}

static void SeamConnect(void) {            // on gSeamQueue
    if (gSeamFd >= 0)
        return;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0)
        return;
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    struct sockaddr_in address = { .sin_len = sizeof(address), .sin_family = AF_INET,
        .sin_port = htons(gSeamPort), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    if (connect(fd, (struct sockaddr*)&address, sizeof(address)) != 0) {
        close(fd);
        return;
    }
    // (QEMU takes the connection before the guest does; renku_windows says
    // where the windows are at once: a close first is none there)
    struct pollfd p = { fd, POLLIN, 0 };
    char peek;
    if (poll(&p, 1, 1000) != 1 || recv(fd, &peek, 1, MSG_PEEK | MSG_DONTWAIT) <= 0) {
        close(fd);
        return;
    }
    gSeamFd = fd;
    [NSThread detachNewThreadWithBlock:^{ SeamRead(fd); }];
    SeamSendAppearance(fd);
    // (0112: where the main display is, or that there is one)
    NSData* hint = [(gSpanHint ?: @"displays none\n") dataUsingEncoding:NSUTF8StringEncoding];
    send(fd, hint.bytes, hint.length, 0);
}

// --- in and out

static NSWindow* SeamQemuWindow(void) {
    for (NSWindow* window in NSApp.windows) {
        if ([window.contentView isKindOfClass:objc_getClass("QemuCocoaView")])
            return window;
    }
    return nil;
}

// Every display's visible part and its scale, the host's display first:
// NSValue rect, NSNumber scale, ... (gSeamFakeScreens: a test's)
static NSArray* gSeamFakeScreens;
static NSArray* SeamScreens(void) {
    if (gSeamFakeScreens.count > 0)
        return gSeamFakeScreens;
    NSMutableArray* out = [NSMutableArray array];
    NSScreen* host = gSeamHost.screen ?: NSScreen.mainScreen;
    NSMutableArray<NSScreen*>* all = [NSScreen.screens mutableCopy];
    if (host != nil && [all containsObject:host]) {
        [all removeObject:host];
        [all insertObject:host atIndex:0];
    }
    for (NSScreen* screen in all) {
        [out addObject:[NSValue valueWithRect:screen.visibleFrame]];
        [out addObject:@(screen.backingScaleFactor > 0 ? screen.backingScaleFactor : 1)];
    }
    return out;
}

static BOOL SeamCanEnter(void) {
    NSWindow* host = SeamQemuWindow();
    return !gSeamOn && gOverlay == nil && host != nil
        && (host.styleMask & NSWindowStyleMaskFullScreen) == 0;
}

// The guest restarted: renku_windows' connection is dropped (its windows
// gone with it), QEMU's window comes back for the boot, and seamless mode
// again once renku_windows says where the windows are.
static void SeamGuestReset(void) {         // main thread
    dispatch_async(gSeamQueue, ^{
        if (gSeamFd >= 0)
            shutdown(gSeamFd, SHUT_RDWR);  // SeamRead ends, SeamConnect again
    });
    gSeamLast = nil;
    if (gSeamOn) {
        SeamLeave();
        gSeamWanted = YES;
    }
}

static void SeamEnter(void) {
    if (gSeamOn || gOverlay != nil)
        return;
    NSWindow* host = SeamQemuWindow();
    if (host == nil || (host.styleMask & NSWindowStyleMaskFullScreen) != 0) {
        NSBeep();
        return;
    }
    NSScreen* screen = host.screen ?: NSScreen.mainScreen;
    gSeamHost = host;
    gSeamView = host.contentView;
    // RenkuOS's screen covers every display's visible part (what is between
    // displays too: a window there is not seen), in pixels of the densest
    NSArray* screens = SeamScreens();
    NSRect hostVisible = screens.count > 0 ? [screens[0] rectValue] : screen.visibleFrame;
    gSeamVisible = NSZeroRect;
    CGFloat scale = 1;
    for (NSInteger i = 0; i < (NSInteger)screens.count; i += 2) {
        gSeamVisible = NSIsEmptyRect(gSeamVisible) ? [screens[i] rectValue]
            : NSUnionRect(gSeamVisible, [screens[i] rectValue]);
        scale = MAX(scale, [(NSNumber*)screens[i + 1] doubleValue]);
    }
    if (NSIsEmptyRect(gSeamVisible)) {
        gSeamVisible = screen.visibleFrame;
        scale = screen.backingScaleFactor > 0 ? screen.backingScaleFactor : 1;
    }
    // as large as virtio_gpu's framebuffer goes (0040: 7680x4320)
    scale = MIN(scale, MIN(7680 / gSeamVisible.size.width, 4320 / gSeamVisible.size.height));
    gSeamSize = NSMakeSize(floor(gSeamVisible.size.width * scale),
        floor(gSeamVisible.size.height * scale));
    gSeamScreenFactor = NSMakeSize(hostVisible.size.width / gSeamVisible.size.width,
        hostVisible.size.height / gSeamVisible.size.height);
    gSeamWindows = gSeamWindows ?: [NSMutableDictionary dictionary];
    gSeamDirty = CGRectNull;
    gSeamOn = YES;
    SetUpDockMenu();
    // QEMU's window stays on the screen (QEMU reads the display's size and
    // dpi through it), unseen and out of the way
    gSeamHostFrame = host.frame;
    gSeamHostAlpha = host.alphaValue;
    gSeamHostBehavior = host.collectionBehavior;
    host.alphaValue = 0;
    host.ignoresMouseEvents = YES;
    host.collectionBehavior = NSWindowCollectionBehaviorTransient
        | NSWindowCollectionBehaviorIgnoresCycle;
    [host orderBack:nil];
    Refresh(gSeamView);
    fprintf(stderr, "qemu-notch: seamless, RenkuOS's screen %.0fx%.0f\n",
        gSeamSize.width, gSeamSize.height);
    if (gSeamLast != nil)
        SeamApply(gSeamLast, gSeamScreenW, gSeamScreenH);
}

static void SeamLeave(void) {
    if (!gSeamOn)
        return;
    gSeamOn = NO;
    for (NSWindow* window in gSeamWindows.allValues)
        [window orderOut:nil];
    [gSeamWindows removeAllObjects];
    NSWindow* host = gSeamHost;
    gSeamHost = nil;
    host.alphaValue = gSeamHostAlpha;
    host.ignoresMouseEvents = NO;
    host.collectionBehavior = gSeamHostBehavior;
    // (a new guest surface meanwhile, a restart's, resized it)
    if (host != nil && !NSIsEmptyRect(gSeamHostFrame) && !NSEqualRects(host.frame, gSeamHostFrame))
        [host setFrame:gSeamHostFrame display:NO];
    [host makeKeyAndOrderFront:nil];
    Refresh(gSeamView);
    gSeamFrontApp = nil;
    gSeamFrontName = nil;
    SeamShowIdentity();
    gSeamMenuToken = 0;
    SeamMenusRestore();
    fprintf(stderr, "qemu-notch: seamless left\n");
}

static void SeamToggle(void) {
    gSeamOn ? SeamLeave() : SeamEnter();
}

@interface QNSeamMenuTarget : NSObject
@end
@implementation QNSeamMenuTarget
- (void)toggleSeamless:(id)sender { SeamToggle(); }
- (BOOL)validateMenuItem:(NSMenuItem*)item {
    item.state = gSeamOn ? NSControlStateValueOn : NSControlStateValueOff;
    return gSeamFd >= 0 || gSeamOn;
}
@end

static void SetUpSeamless(void) {
    const char* port = getenv("QEMU_SEAMLESS_PORT");
    if (port == NULL || atoi(port) <= 0)
        return;
    Class view = objc_getClass("QemuCocoaView");
    gPixmanIvar = view != Nil ? class_getInstanceVariable(view, "pixman_image") : NULL;
    gPixmanData = dlsym(RTLD_DEFAULT, "pixman_image_get_data");
    gPixmanWidth = dlsym(RTLD_DEFAULT, "pixman_image_get_width");
    gPixmanHeight = dlsym(RTLD_DEFAULT, "pixman_image_get_height");
    gPixmanStride = dlsym(RTLD_DEFAULT, "pixman_image_get_stride");
    gPixmanRef = dlsym(RTLD_DEFAULT, "pixman_image_ref");
    gPixmanUnref = dlsym(RTLD_DEFAULT, "pixman_image_unref");
    Method needs = view != Nil
        ? class_getInstanceMethod(view, @selector(setNeedsDisplayInRect:)) : NULL;
    if (gPixmanIvar == NULL || gPixmanData == NULL || gPixmanUnref == NULL || needs == NULL) {
        fprintf(stderr, "qemu-notch: no QemuCocoaView pixman_image, no seamless\n");
        return;
    }
    // (QemuCocoaView's own, not NSView's for every view)
    class_addMethod(view, @selector(setNeedsDisplayInRect:), method_getImplementation(needs),
        method_getTypeEncoding(needs));
    needs = class_getInstanceMethod(view, @selector(setNeedsDisplayInRect:));
    gSetNeedsDisplayInRect = method_setImplementation(needs, (IMP)SetNeedsDisplayInRect);
    InstallSizing();

    gSeamPort = atoi(port);
    gSeamFetchLock = [NSCondition new];
    gSeamFetched = [NSMutableDictionary dictionary];
    const char* menus = getenv("QEMU_SEAMLESS_MENUS");
    gSeamMenusOff = menus != NULL && strcmp(menus, "0") == 0;
    gSeamQMPPath = getenv("QEMU_SEAMLESS_QMP");
    const char* swap = getenv("QEMU_SEAMLESS_SWAP_CMD");
    gSeamSwap = swap != NULL && strcmp(swap, "1") == 0;
    const char* start = getenv("QEMU_SEAMLESS");
    gSeamWanted = start != NULL && strcmp(start, "1") == 0;
    const char* pixels = getenv("QEMU_SEAMLESS_PIXELS");
    gSeamPixelsOff = pixels != NULL && strcmp(pixels, "0") == 0;
    gSeamQueue = dispatch_queue_create("qemu-notch seamless", DISPATCH_QUEUE_SERIAL);
    gSeamQMPQueue = dispatch_queue_create("qemu-notch seamless qmp", DISPATCH_QUEUE_SERIAL);
    static dispatch_source_t timer;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gSeamQueue);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
        2 * NSEC_PER_SEC, NSEC_PER_SEC / 2);
    dispatch_source_set_event_handler(timer, ^{
        SeamConnect();
        dispatch_async(gSeamQMPQueue, ^{ SeamQMPConnect(); });
    });
    dispatch_resume(timer);
    const char* follow = getenv("QEMU_FOLLOW_APPEARANCE");
    gSeamAppearance = follow == NULL || strcmp(follow, "0") != 0;
    if (gSeamAppearance) {
        [[NSDistributedNotificationCenter defaultCenter]
            addObserverForName:@"AppleInterfaceThemeChangedNotification" object:nil queue:nil
            usingBlock:^(NSNotification* note) {
                dispatch_async(gSeamQueue, ^{ SeamSendAppearance(gSeamFd); });
            }];
    }

    static QNSeamMenuTarget* target;
    target = [QNSeamMenuTarget new];
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification
        object:nil queue:nil usingBlock:^(NSNotification* note) {
            NSMenu* menu = [NSApp.mainMenu itemWithTitle:@"View"].submenu;
            if (menu == nil)
                return;
            [menu addItem:[NSMenuItem separatorItem]];
            NSMenuItem* item = [[NSMenuItem alloc] initWithTitle:@"Seamless"
                action:@selector(toggleSeamless:) keyEquivalent:@"s"];
            item.keyEquivalentModifierMask = NSEventModifierFlagControl | NSEventModifierFlagCommand;
            item.target = target;
            [menu addItem:item];
        }];
    // the screen's visible part changes with the Dock or the display
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidChangeScreenParametersNotification
        object:nil queue:nil usingBlock:^(NSNotification* note) {
            if (gSeamOn) {
                SeamLeave();
                SeamEnter();
            }
        }];
}

// --- full screen across displays ---------------------------------------------
// (see "Several displays" at the top)

@interface QNSpanWindow : NSWindow
@property CGRect guestRect;                // its part of RenkuOS's screen, pixels (top left)
@end
@implementation QNSpanWindow
// keys stay QEMU's view's: it takes them whichever window the pointer is in
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

static NSMutableArray<QNSpanWindow*>* gSpanWindows;    // main thread
static NSRect gSpanUnion;                  // every display, the Mac's points
static NSSize gSpanScale;                  // RenkuOS's pixels a point
static CGRect gSpanHost;                   // the full-screen display's part, pixels (top left)
static CGRect gSpanDirty;                  // main thread, guest pixels
static BOOL gSpanPaintPending;
static NSArray<NSString*>* gSpanFake;      // a test's displays ("displays" below)
static IMP gUpdateBounds, gHandleMouseEvent, gMouseExited;
static Ivar gScreenIvar, gAbsoluteIvar;

// The guest's screen as QEMU has it (its QEMUScreen: width, height)
static NSSize GuestScreen(NSView* view) {
    if (view == nil || gScreenIvar == NULL)
        return NSZeroSize;
    const int* screen = (const int*)((char*)(__bridge void*)view + ivar_getOffset(gScreenIvar));
    return NSMakeSize(screen[0], screen[1]);
}

// Whether QEMU's view shows its display's part: spanning, and the guest's
// screen already the size proposed for that (until it switches, the view
// shows all of it, as on one display)
static BOOL SpanShown(NSView* view) {
    return gSpanOn && view != nil && view == gView && NSEqualSizes(GuestScreen(view), gSpanSize);
}

// The displays' frames, points, the full-screen one's first: a test's
// ("host": the real one; "right:<w>x<h>": one to the right of the one
// before, their tops level; "<x>,<y>,<w>,<h>"), or the real ones.
static NSArray<NSValue*>* SpanScreens(void) {
    NSScreen* host = gOverlay.fullScreenWindow.screen ?: gOverlay.screen ?: NSScreen.mainScreen;
    NSMutableArray<NSValue*>* out = [NSMutableArray array];
    if (gSpanFake != nil) {
        for (NSString* entry in gSpanFake) {
            NSRect frame = NSZeroRect;
            int w, h;
            NSArray<NSString*>* v = [entry componentsSeparatedByString:@","];
            if ([entry isEqual:@"host"])
                frame = host.frame;
            else if (sscanf(entry.UTF8String, "right:%dx%d", &w, &h) == 2 && out.count > 0) {
                NSRect before = out.lastObject.rectValue;
                frame = NSMakeRect(NSMaxX(before), NSMaxY(before) - h, w, h);
            } else if (v.count == 4)
                frame = NSMakeRect(v[0].doubleValue, v[1].doubleValue, v[2].doubleValue,
                    v[3].doubleValue);
            if (!NSIsEmptyRect(frame))
                [out addObject:[NSValue valueWithRect:frame]];
        }
        return out;
    }
    if (host != nil)
        [out addObject:[NSValue valueWithRect:host.frame]];
    for (NSScreen* screen in NSScreen.screens) {
        if (screen != host)
            [out addObject:[NSValue valueWithRect:screen.frame]];
    }
    return out;
}

// A display's frame (points) as its part of RenkuOS's screen (pixels, top
// left), rounded so that neighbours meet
static CGRect SpanGuestRect(NSRect frame) {
    double x0 = round((NSMinX(frame) - NSMinX(gSpanUnion)) * gSpanScale.width);
    double x1 = round((NSMaxX(frame) - NSMinX(gSpanUnion)) * gSpanScale.width);
    double y0 = round((NSMaxY(gSpanUnion) - NSMaxY(frame)) * gSpanScale.height);
    double y1 = round((NSMaxY(gSpanUnion) - NSMinY(frame)) * gSpanScale.height);
    return CGRectMake(x0, y0, x1 - x0, y1 - y0);
}

// A point of the Mac's screen (any display's) on RenkuOS's screen
static NSPoint SpanToGuest(NSPoint screen) {
    return NSMakePoint((screen.x - NSMinX(gSpanUnion)) * gSpanScale.width,
        (NSMaxY(gSpanUnion) - screen.y) * gSpanScale.height);
}

static void SpanSendHint(NSString* line) {
    if (gSeamQueue == nil)
        return;
    dispatch_async(gSeamQueue, ^{
        gSpanHint = line;
        NSData* data = [(line ?: @"displays none\n") dataUsingEncoding:NSUTF8StringEncoding];
        if (gSeamFd >= 0)
            send(gSeamFd, data.bytes, data.length, 0);
    });
}

static CGImageRef SpanCrop(void* image, CGRect crop) {
    int width = gPixmanWidth(image), height = gPixmanHeight(image);
    int stride = gPixmanStride(image);
    crop = CGRectIntersection(crop, CGRectMake(0, 0, width, height));
    if (CGRectIsEmpty(crop))
        return NULL;
    size_t x = crop.origin.x, y = crop.origin.y, w = crop.size.width, h = crop.size.height;
    char* data = (char*)gPixmanData(image) + y * stride + x * 4;
    CGDataProviderRef provider = CGDataProviderCreateWithData(gPixmanRef(image), data,
        (h - 1) * stride + w * 4, SeamReleaseImage);
    static CGColorSpaceRef space;
    if (space == NULL)
        space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef picture = CGImageCreate(w, h, 8, 32, stride, space,
        kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst, provider, NULL, NO,
        kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    return picture;
}

static void SpanPaint(void) {
    gSpanPaintPending = NO;
    CGRect dirty = gSpanDirty;
    gSpanDirty = CGRectNull;
    if (!gSpanOn || CGRectIsNull(dirty) || gView == nil)
        return;
    void* image = *(void**)((char*)(__bridge void*)gView + ivar_getOffset(gPixmanIvar));
    BOOL whole = image != NULL && gPixmanWidth(image) == gSpanSize.width
        && gPixmanHeight(image) == gSpanSize.height;
    for (QNSpanWindow* window in gSpanWindows) {
        if (!CGRectIntersectsRect(window.guestRect, dirty))
            continue;
        // (not yet RenkuOS's screen across displays: nothing to show here)
        CGImageRef picture = whole ? SpanCrop(image, window.guestRect) : NULL;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        window.contentView.layer.contents = (__bridge id)picture;
        [CATransaction commit];
        if (picture != NULL)
            CGImageRelease(picture);
    }
}

static void SpanInvalidate(CGRect guest) {
    gSpanDirty = CGRectUnion(gSpanDirty, guest);
    if (gSpanPaintPending)
        return;
    gSpanPaintPending = YES;
    // at most 60 times a second
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 60),
        dispatch_get_main_queue(), ^{ SpanPaint(); });
}

// QEMU's mouse grab: the pointer goes to the guest and Command combinations
// with it, and the Mac's pointer is hidden -- over every display RenkuOS
// covers, not only the one QEMU's view is on
static BOOL SpanGrabbed(void) {
    return gView != nil && [gView respondsToSelector:@selector(isMouseGrabbed)]
        && ((BOOL (*)(id, SEL))objc_msgSend)(gView, @selector(isMouseGrabbed));
}

static void SpanGrab(void) {
    // (an absolute pointer only, the tablet's: a relative one QEMU would
    // hold in place)
    BOOL absolute = gView != nil && gAbsoluteIvar != NULL
        && *(BOOL*)((char*)(__bridge void*)gView + ivar_getOffset(gAbsoluteIvar));
    if (absolute && !SpanGrabbed() && [gView respondsToSelector:@selector(grabMouse)])
        ((void (*)(id, SEL))objc_msgSend)(gView, @selector(grabMouse));
}

// Whether the pointer is over RenkuOS: one of these windows, or QEMU's
static BOOL SpanPointerInside(void) {
    NSPoint at = NSEvent.mouseLocation;
    if (gOverlay != nil && NSPointInRect(at, gOverlay.frame))
        return YES;
    for (QNSpanWindow* window in gSpanWindows) {
        if (NSPointInRect(at, window.frame))
            return YES;
    }
    return NO;
}

static NSString* SpanPointerEvents(NSPoint screen) {
    NSPoint guest = SpanToGuest(screen);
    long x = gSpanSize.width > 1 ? lround(guest.x * 0x7fff / (gSpanSize.width - 1)) : 0;
    long y = gSpanSize.height > 1 ? lround(guest.y * 0x7fff / (gSpanSize.height - 1)) : 0;
    x = MAX(0, MIN(0x7fff, x));
    y = MAX(0, MIN(0x7fff, y));
    return [NSString stringWithFormat:
        @"{\"type\":\"abs\",\"data\":{\"axis\":\"x\",\"value\":%ld}},"
        @"{\"type\":\"abs\",\"data\":{\"axis\":\"y\",\"value\":%ld}}", x, y];
}

@interface QNSpanView : NSView
@end
@implementation QNSpanView
- (BOOL)acceptsFirstMouse:(NSEvent*)event { return YES; }
- (void)updateTrackingAreas {
    for (NSTrackingArea* area in self.trackingAreas)
        [self removeTrackingArea:area];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
        options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways
            | NSTrackingInVisibleRect
        owner:self userInfo:nil]];
    [super updateTrackingAreas];
}
- (void)pointer:(NSEvent*)event button:(const char*)button down:(BOOL)down {
    if (!gSpanOn)
        return;
    SpanGrab();
    NSPoint screen = [self.window convertPointToScreen:event.locationInWindow];
    NSString* events = SpanPointerEvents(screen);
    if (button != NULL)
        events = [events stringByAppendingFormat:
            @",{\"type\":\"btn\",\"data\":{\"down\":%s,\"button\":\"%s\"}}",
            down ? "true" : "false", button];
    SeamSendEvents(events);
}
- (void)mouseEntered:(NSEvent*)event { [self pointer:event button:NULL down:NO]; }
- (void)mouseExited:(NSEvent*)event {
    // (a drag goes on; over QEMU's view or another of these the grab stays)
    if (NSEvent.pressedMouseButtons == 0 && !SpanPointerInside() && SpanGrabbed()
        && [gView respondsToSelector:@selector(ungrabMouse)])
        ((void (*)(id, SEL))objc_msgSend)(gView, @selector(ungrabMouse));
}
- (void)mouseMoved:(NSEvent*)event { [self pointer:event button:NULL down:NO]; }
- (void)mouseDragged:(NSEvent*)event { [self pointer:event button:NULL down:NO]; }
- (void)rightMouseDragged:(NSEvent*)event { [self pointer:event button:NULL down:NO]; }
- (void)otherMouseDragged:(NSEvent*)event { [self pointer:event button:NULL down:NO]; }
- (void)mouseDown:(NSEvent*)event { [self pointer:event button:"left" down:YES]; }
- (void)mouseUp:(NSEvent*)event { [self pointer:event button:"left" down:NO]; }
- (void)rightMouseDown:(NSEvent*)event { [self pointer:event button:"right" down:YES]; }
- (void)rightMouseUp:(NSEvent*)event { [self pointer:event button:"right" down:NO]; }
- (void)otherMouseDown:(NSEvent*)event { [self pointer:event button:"middle" down:YES]; }
- (void)otherMouseUp:(NSEvent*)event { [self pointer:event button:"middle" down:NO]; }
// (scrolling: QEMU takes the wheel whichever window it is over, at the
// guest's pointer, which these windows have moved there)
- (void)magnifyWithEvent:(NSEvent*)event {
    [self pointer:event button:NULL down:NO];
    GestureMagnify(event);
}
- (void)smartMagnifyWithEvent:(NSEvent*)event {
    [self pointer:event button:NULL down:NO];
    GestureSmartMagnify(event);
}
- (void)swipeWithEvent:(NSEvent*)event { GestureSwipe(event); }
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info {
    return DraggingEntered(self, _cmd, info);
}
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info {
    return DraggingEntered(self, _cmd, info);
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    NSArray<NSURL*>* files = [info.draggingPasteboard readObjectsForClasses:@[[NSURL class]]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (files.count == 0 || !gSpanOn || gSpanSize.width <= 0 || gSpanSize.height <= 0)
        return NO;
    NSPoint guest = SpanToGuest([self.window convertPointToScreen:info.draggingLocation]);
    DropFiles(files, guest.x / gSpanSize.width, guest.y / gSpanSize.height);
    return YES;
}
@end

static QNSpanWindow* SpanNewWindow(void) {
    QNSpanWindow* window = [[QNSpanWindow alloc] initWithContentRect:NSMakeRect(0, 0, 640, 480)
        styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO;
    window.level = NSMainMenuWindowLevel + 1;
    window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
        | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary
        | NSWindowCollectionBehaviorIgnoresCycle;
    window.hidesOnDeactivate = YES;
    window.backgroundColor = NSColor.blackColor;
    window.hasShadow = NO;
    window.acceptsMouseMovedEvents = YES;
    window.title = @"RenkuOS";
    QNSpanView* view = [[QNSpanView alloc] initWithFrame:NSMakeRect(0, 0, 640, 480)];
    view.wantsLayer = YES;
    view.layer.backgroundColor = NSColor.blackColor.CGColor;
    view.layer.contentsGravity = kCAGravityResize;
    view.layer.magnificationFilter = kCAFilterLinear;
    view.layer.minificationFilter = kCAFilterLinear;
    [view registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    window.contentView = view;
    return window;
}

// Stops spanning: the other displays' windows go, QEMU's view shows all of
// the guest's screen again, renku_windows hears there is one display. (The
// caller proposes the size again.)
static void SpanStop(void) {
    if (!gSpanOn)
        return;
    gSpanOn = NO;
    for (QNSpanWindow* window in gSpanWindows)
        [window orderOut:nil];
    [gSpanWindows removeAllObjects];
    gSpanScreenFactor = NSMakeSize(1, 1);
    if (gView != nil && gUpdateBounds != NULL)
        ((void (*)(id, SEL))gUpdateBounds)(gView, @selector(updateBounds));
    [gView setNeedsDisplay:YES];
    SpanSendHint(nil);
    fprintf(stderr, "qemu-notch: full screen on one display\n");
}

// Spans every display in full screen, again with the displays there are
// now; or goes back to one.
static void SpanUpdate(void) {
    if (gOverlay == nil || gSpanOff || gSize.width <= 0 || gUpdateBounds == NULL
        || gSeamPort <= 0 || gSeamQMPPath == NULL) {
        if (gSpanOn) {
            SpanStop();
            Refresh(gView);
        }
        return;
    }
    NSArray<NSValue*>* screens = SpanScreens();
    if (screens.count < 2) {
        if (gSpanOn) {
            SpanStop();
            Refresh(gView);
        }
        return;
    }
    NSRect host = screens[0].rectValue;
    NSRect all = host;
    for (NSValue* screen in screens)
        all = NSUnionRect(all, screen.rectValue);
    // the full-screen display's part the size proposed there; the rest at
    // that scale, as large as virtio_gpu goes (0099: 7680x4320)
    double sx = gSize.width / host.size.width, sy = gSize.height / host.size.height;
    double cap = MIN(1, MIN(7680 / (all.size.width * sx), 4320 / (all.size.height * sy)));
    sx *= cap;
    sy *= cap;
    NSSize size = NSMakeSize(round(all.size.width * sx), round(all.size.height * sy));
    gSpanUnion = all;
    gSpanScale = NSMakeSize(sx, sy);
    CGRect hostRect = SpanGuestRect(host);
    BOOL same = gSpanOn && NSEqualSizes(size, gSpanSize) && CGRectEqualToRect(hostRect, gSpanHost)
        && gSpanWindows.count == screens.count - 1;
    for (NSUInteger i = 1; same && i < screens.count; i++) {
        same = NSEqualRects(gSpanWindows[i - 1].frame, screens[i].rectValue)
            && CGRectEqualToRect(gSpanWindows[i - 1].guestRect, SpanGuestRect(screens[i].rectValue));
    }
    if (same)
        return;

    gSpanOn = YES;
    gSpanSize = size;
    gSpanHost = hostRect;
    gSpanScreenFactor = NSMakeSize(hostRect.size.width / size.width,
        hostRect.size.height / size.height);
    gSpanWindows = gSpanWindows ?: [NSMutableArray array];
    while (gSpanWindows.count > screens.count - 1) {
        [gSpanWindows.lastObject orderOut:nil];
        [gSpanWindows removeLastObject];
    }
    while (gSpanWindows.count < screens.count - 1)
        [gSpanWindows addObject:SpanNewWindow()];
    for (NSUInteger i = 1; i < screens.count; i++) {
        QNSpanWindow* window = gSpanWindows[i - 1];
        window.guestRect = SpanGuestRect(screens[i].rectValue);
        window.contentView.layer.contents = nil;
        [window setFrame:screens[i].rectValue display:NO];
        [window orderFront:nil];
    }
    SpanSendHint([NSString stringWithFormat:@"displays %.0f %.0f %.0f %.0f %.0f %.0f\n",
        size.width, size.height, hostRect.origin.x, hostRect.origin.y,
        CGRectGetMaxX(hostRect) - 1, CGRectGetMaxY(hostRect) - 1]);
    Refresh(gView);
    SpanInvalidate(CGRectInfinite);
    fprintf(stderr, "qemu-notch: full screen across %lu displays, RenkuOS's screen %.0fx%.0f, "
        "the full-screen display's part %.0fx%.0f at %.0f,%.0f\n", (unsigned long)screens.count,
        size.width, size.height, hostRect.size.width, hostRect.size.height,
        hostRect.origin.x, hostRect.origin.y);
}

// QEMU sizes its view's bounds to the guest's screen; across displays they
// are its display's part of it (bottom left origin), and QEMU draws that part
static void UpdateBounds(NSView* self, SEL _cmd) {
    if (SpanShown(self)) {
        [self setBounds:NSMakeRect(gSpanHost.origin.x,
            gSpanSize.height - CGRectGetMaxY(gSpanHost), gSpanHost.size.width,
            gSpanHost.size.height)];
        [self setNeedsDisplay:YES];
        SpanInvalidate(CGRectInfinite);
        return;
    }
    ((void (*)(id, SEL))gUpdateBounds)(self, _cmd);
}

// QEMU's pointer: where in its window, scaled by the guest's screen over its
// view's height, which across displays leaves out where its part is: passed
// as the point that comes to the same pixel of the whole screen
static void HandleMouseEvent(NSView* self, SEL _cmd, NSEvent* event) {
    BOOL absolute = gAbsoluteIvar != NULL
        && *(BOOL*)((char*)(__bridge void*)self + ivar_getOffset(gAbsoluteIvar));
    NSRect frame = ((NSRect (*)(id, SEL))gViewFrame)(self, @selector(frame));
    if (absolute && SpanShown(self) && frame.size.height > 0) {
        NSPoint guest = [self convertPoint:event.locationInWindow fromView:nil];
        double d = gSpanSize.height / frame.size.height;
        @try {
            // (a move has no number, clicks or pressure to ask it for)
            BOOL move = event.type == NSEventTypeMouseMoved;
            NSEvent* moved = [NSEvent mouseEventWithType:event.type
                location:NSMakePoint(guest.x / d, guest.y / d) modifierFlags:event.modifierFlags
                timestamp:event.timestamp windowNumber:event.windowNumber context:nil
                eventNumber:move ? 0 : event.eventNumber clickCount:move ? 0 : event.clickCount
                pressure:move ? 0 : event.pressure];
            if (moved != nil)
                event = moved;
        } @catch (NSException* exception) {
        }
    }
    ((void (*)(id, SEL, NSEvent*))gHandleMouseEvent)(self, _cmd, event);
}

// QEMU lets go of the pointer when it leaves the view; across displays not
// for another display's window, nor in a drag going on to one
static void MouseExited(NSView* self, SEL _cmd, NSEvent* event) {
    if (gSpanOn && self == gView && (NSEvent.pressedMouseButtons != 0 || SpanPointerInside()))
        return;
    ((void (*)(id, SEL, NSEvent*))gMouseExited)(self, _cmd, event);
}

static void SetUpSpan(void) {
    Class view = objc_getClass("QemuCocoaView");
    Method bounds = view ? class_getInstanceMethod(view, @selector(updateBounds)) : NULL;
    Method mouse = view ? class_getInstanceMethod(view, @selector(handleMouseEvent:)) : NULL;
    Method exited = view ? class_getInstanceMethod(view, @selector(mouseExited:)) : NULL;
    gScreenIvar = view ? class_getInstanceVariable(view, "screen") : NULL;
    gAbsoluteIvar = view ? class_getInstanceVariable(view, "isAbsoluteEnabled") : NULL;
    if (gSpanOff || bounds == NULL || mouse == NULL || exited == NULL || gScreenIvar == NULL
        || gViewFrame == NULL || gPixmanIvar == NULL || gPixmanData == NULL) {
        if (!gSpanOff)
            fprintf(stderr, "qemu-notch: no full screen across displays here\n");
        gSpanOff = YES;
        return;
    }
    // (QemuCocoaView's own methods: no other view changes)
    gUpdateBounds = method_setImplementation(bounds, (IMP)UpdateBounds);
    gHandleMouseEvent = method_setImplementation(mouse, (IMP)HandleMouseEvent);
    gMouseExited = method_setImplementation(exited, (IMP)MouseExited);
}

// --- test hook -------------------------------------------------------------
// QEMU_NOTCH_TEST=<unix socket>: tests/window-e2e.sh drives what a person
// would do with the window, a command a line, each answered with a line
// ("ok ..." or "no ..."):
//
//   close                    the window's close button
//   drop <x> <y> <file>      files dropped where, fractions of the screen
//   seamless on|off          View > Seamless
//   windows                  "ok <n> <visible x y w h> <guest w h>", then
//                            per seamless window "<token> <x> <y> <w> <h>
//                            <key 0|1> <gx> <gy> <gw> <gh>": the Mac's
//                            points (bottom left origin), then the guest's
//                            pixels (top left)
//   picture <token> <ppm>    what that window shows, as a PPM (P6) file
//                            (its own pixels where it is covered included)
//   pixels <token>           "ok <covered 0|1> <shown 0|1> <PNG WxH or
//                            none>": what is known of its own pixels (0095)
//   dock                     "ok <signature in front> <icon WxH or none>",
//                            then a line a Dock menu item: "<tag> <indent>
//                            <state> <title>" (seamless only)
//   dockpick <n>             the Dock menu's item n (from 0) chosen
//   damage                   "ok <calls> <area> <view area>": what QEMU
//                            marked as changed in its view so far, points
//   click <x> <y>            a click at a point of the guest's screen, as a
//                            seamless window passes it on
//   cpu                      "ok <user s> <system s>" QEMU has used
//   inputsource <id> [<mode>] the Mac's input source changed to that one:
//                            "ok <what RenkuOS is told, ; between lines>"
//   screens [<x>,<y>,<w>,<h>,<scale> ...]  seamless (again) as if these were
//                            the displays (points, the host's first; none:
//                            the real ones): "ok <guest w>x<guest h>"
//   dragout <token> <dir>    a press in that seamless window and the pointer
//                            off it, as if to the Finder: what RenkuOS
//                            drags is fetched into dir (0081)
//   dragresult               "ok <d|f path>|...", "no <why>", or "wait"
//   menubar                  "ok <n>", then the menu bar's titles a line
//                            each, RenkuOS's marked "* " (0080)
//   choose <menu>/<item>     that item of RenkuOS's menu chosen, by titles
//   fullscreen on|off        QEMU's view into the overlay and out, as entering
//                            and leaving full screen do (no Space of its own)
//   fullscreen native[-off]  into macOS's own full screen, in a Space, or out
//                            of it (the overlay follows): for a Mac's own
//                            displays; "not active" until QEMU is the active
//                            app (a click on its window)
//   displays [<display> ...] full screen as if these were the displays
//                            (points, the full-screen one first: "host" the
//                            real one, "right:<w>x<h>" one to the right of
//                            the one before, tops level, or "<x>,<y>,<w>,<h>";
//                            none: the real ones), answered as "span"
//   span                     "ok <n> <guest w> <guest h> <x> <y> <w> <h>": the
//                            other displays' windows, RenkuOS's screen, the
//                            full-screen display's part of it (pixels, top
//                            left); then a line a window "<i> <x> <y> <w> <h>",
//                            its part (n 0: on one display)
//   spanpicture <i> <ppm>    what window i shows, as a PPM (P6) file
//   spanclick <i> <x> <y>    a click in window i, at fractions of it, as the
//                            Mac would pass it: "ok <guest x> <guest y>"
static NSString* SpanState(void) {
    if (!gSpanOn)
        return @"ok 0 0 0 0 0 0 0";
    NSMutableString* out = [NSMutableString stringWithFormat:@"ok %lu %.0f %.0f %.0f %.0f %.0f %.0f",
        (unsigned long)gSpanWindows.count, gSpanSize.width, gSpanSize.height,
        gSpanHost.origin.x, gSpanHost.origin.y, gSpanHost.size.width, gSpanHost.size.height];
    for (NSUInteger i = 0; i < gSpanWindows.count; i++) {
        CGRect r = gSpanWindows[i].guestRect;
        [out appendFormat:@"\n%lu %.0f %.0f %.0f %.0f", (unsigned long)i, r.origin.x, r.origin.y,
            r.size.width, r.size.height];
    }
    return out;
}

static BOOL WritePPM(CGImageRef picture, NSString* path) {
    size_t w = CGImageGetWidth(picture), h = CGImageGetHeight(picture);
    NSMutableData* rgba = [NSMutableData dataWithLength:w * h * 4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(rgba.mutableBytes, w, h, 8, w * 4, space,
        kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (context == NULL)
        return NO;
    CGContextDrawImage(context, CGRectMake(0, 0, w, h), picture);
    CGContextRelease(context);
    NSMutableData* ppm = [[[NSString stringWithFormat:@"P6\n%zu %zu\n255\n", w, h]
        dataUsingEncoding:NSASCIIStringEncoding] mutableCopy];
    const uint8_t* pixel = rgba.bytes;
    for (size_t i = 0; i < w * h; i++)
        [ppm appendBytes:pixel + i * 4 length:3];
    return [ppm writeToFile:path atomically:YES];
}

static NSString* TestCommand(NSString* line) {
    NSArray<NSString*>* words = [line componentsSeparatedByString:@" "];
    NSString* command = words.firstObject;
    if ([command isEqual:@"fullscreen"] && words.count >= 2) {
        NSWindow* window = SeamQemuWindow();
        // "native" / "native-off": into macOS's own full screen, a Space of
        // its own, or out of it, as Cmd-F or the green button does (the
        // overlay follows); answers at once, "span" then says where it is
        if ([words[1] isEqual:@"native"] || [words[1] isEqual:@"native-off"]) {
            // in full screen QEMU's view is in the overlay: the window that
            // went full screen is the overlay's, not the one holding the view
            if (gOverlay != nil)
                window = gOverlay.fullScreenWindow;
            if (window == nil)
                return @"no window";
            BOOL in = gOverlay != nil || (window.styleMask & NSWindowStyleMaskFullScreen) != 0;
            if (in == [words[1] isEqual:@"native"])
                return gOverlay != nil ? @"ok there" : @"ok there, no overlay";
            // macOS ignores this while QEMU is not the active app, and an app
            // started in the background cannot make itself active: a click on
            // QEMU's window first, then this again
            if (!NSApp.active)
                return @"not active";
            [window toggleFullScreen:nil];
            return @"ok asked";
        }
        if ([words[1] isEqual:@"on"] && gOverlay == nil && window != nil)
            EnterOverlay(window);
        else if ([words[1] isEqual:@"off"] && gOverlay != nil) {
            NSWindow* full = gOverlay.fullScreenWindow;
            LeaveOverlay(full);
            // what QEMU does as macOS's full screen ends (resizeWindow, to
            // the guest's screen as it still is), as that would
            id<NSWindowDelegate> delegate = full.delegate;
            if ([delegate respondsToSelector:@selector(windowDidExitFullScreen:)])
                [delegate windowDidExitFullScreen:[NSNotification
                    notificationWithName:NSWindowDidExitFullScreenNotification object:full]];
        }
        return (gOverlay != nil) == [words[1] isEqual:@"on"] ? @"ok" : @"no";
    }
    if ([command isEqual:@"fsinfo"]) {     // what the windows are, for a test's log
        NSMutableString* out = [NSMutableString stringWithFormat:@"ok active=%d overlay=%d span=%d",
            NSApp.active ? 1 : 0, gOverlay != nil ? 1 : 0, gSpanOn ? 1 : 0];
        for (NSWindow* window in NSApp.windows) {
            NSSize size = ContentSize(window);
            [out appendFormat:@" | %@ content=%@ size=%.0fx%.0f mask=0x%lx visible=%d frame=%@ screen=%@",
                NSStringFromClass(window.class), NSStringFromClass(window.contentView.class),
                size.width, size.height, (unsigned long)window.styleMask, window.visible ? 1 : 0,
                NSStringFromRect(window.frame), NSStringFromRect(window.screen.frame)];
        }
        return out;
    }
    if ([command isEqual:@"displays"]) {
        gSpanFake = words.count > 1 ? [words subarrayWithRange:NSMakeRange(1, words.count - 1)] : nil;
        SpanUpdate();
        return SpanState();
    }
    if ([command isEqual:@"span"])
        return SpanState();
    if ([command isEqual:@"spanpicture"] && words.count >= 3) {
        NSUInteger i = (NSUInteger)words[1].integerValue;
        if (!gSpanOn || i >= gSpanWindows.count)
            return @"no such window";
        CGImageRef picture = (__bridge CGImageRef)gSpanWindows[i].contentView.layer.contents;
        if (picture == NULL)
            return @"no picture";
        return WritePPM(picture, words[2]) ? [NSString stringWithFormat:@"ok %zux%zu",
            CGImageGetWidth(picture), CGImageGetHeight(picture)] : @"no";
    }
    if ([command isEqual:@"spanclick"] && words.count >= 4) {
        NSUInteger i = (NSUInteger)words[1].integerValue;
        if (!gSpanOn || i >= gSpanWindows.count)
            return @"no such window";
        QNSpanWindow* window = gSpanWindows[i];
        NSView* view = window.contentView;
        NSPoint at = NSMakePoint(view.bounds.size.width * words[2].doubleValue,
            view.bounds.size.height * (1 - words[3].doubleValue));
        NSPoint inWindow = [view convertPoint:at toView:nil];
        NSEvent* (^event)(NSEventType) = ^(NSEventType type) {
            return [NSEvent mouseEventWithType:type location:inWindow modifierFlags:0
                timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
                context:nil eventNumber:0 clickCount:1 pressure:type == NSEventTypeLeftMouseUp ? 0 : 1];
        };
        [view mouseDown:event(NSEventTypeLeftMouseDown)];
        [view mouseUp:event(NSEventTypeLeftMouseUp)];
        NSPoint guest = SpanToGuest([window convertPointToScreen:inWindow]);
        return [NSString stringWithFormat:@"ok %.0f %.0f", guest.x, guest.y];
    }
    if ([command isEqual:@"close"]) {
        NSWindow* window = SeamQemuWindow();
        if (window == nil)
            return @"no window";
        [window performClose:nil];
        return @"ok";
    }
    if ([command isEqual:@"drop"] && words.count >= 4) {
        NSString* path = [[words subarrayWithRange:NSMakeRange(3, words.count - 3)]
            componentsJoinedByString:@" "];
        DropFiles(@[[NSURL fileURLWithPath:path]], words[1].doubleValue, words[2].doubleValue);
        return @"ok";
    }
    if ([command isEqual:@"screens"]) {
        NSMutableArray* fake = [NSMutableArray array];
        for (NSUInteger i = 1; i < words.count; i++) {
            NSArray<NSString*>* v = [words[i] componentsSeparatedByString:@","];
            if (v.count != 5)
                return @"no";
            [fake addObject:[NSValue valueWithRect:NSMakeRect(v[0].doubleValue, v[1].doubleValue,
                v[2].doubleValue, v[3].doubleValue)]];
            [fake addObject:@(v[4].doubleValue)];
        }
        gSeamFakeScreens = fake;
        SeamLeave();
        SeamEnter();
        return gSeamOn ? [NSString stringWithFormat:@"ok %.0fx%.0f", gSeamSize.width, gSeamSize.height]
            : @"no";
    }
    if ([command isEqual:@"dragout"] && words.count >= 3)
        return SeamDragOutTest(words[1].intValue, [[words subarrayWithRange:
            NSMakeRange(2, words.count - 2)] componentsJoinedByString:@" "]);
    if ([command isEqual:@"dragresult"])
        return gSeamDragTestResult ?: @"wait";
    if ([command isEqual:@"menubar"]) {
        NSMenu* bar = NSApp.mainMenu;
        NSMutableString* out = [NSMutableString string];
        NSInteger n = 0;
        for (NSMenuItem* item in bar.itemArray) {
            if (item.hidden)
                continue;
            [out appendFormat:@"\n%@%@", [gSeamMenuItems containsObject:item] ? @"* " : @"", item.title];
            n++;
        }
        return [NSString stringWithFormat:@"ok %ld%@", (long)n, out];
    }
    if ([command isEqual:@"choose"] && words.count >= 2) {
        NSArray<NSString*>* titles = [[[words subarrayWithRange:NSMakeRange(1, words.count - 1)]
            componentsJoinedByString:@" "] componentsSeparatedByString:@"/"];
        if (titles.count != 2)
            return @"no";
        for (NSMenuItem* top in gSeamMenuItems) {
            if (![top.title isEqual:titles[0]])
                continue;
            NSMenuItem* item = [top.submenu itemWithTitle:titles[1]];
            if (item == nil || item.action == nil)
                return @"no such item";
            [gSeamMenuChooser choose:item];
            return @"ok";
        }
        return @"no such menu";
    }
    if ([command isEqual:@"seamless"] && words.count >= 2) {
        if ([words[1] isEqual:@"on"])
            SeamEnter();
        else
            SeamLeave();
        return gSeamOn == [words[1] isEqual:@"on"] ? @"ok" : @"no";
    }
    if ([command isEqual:@"appname"])
        return [NSString stringWithFormat:@"ok %@", SeamMenuBarNameNow()];
    if ([command isEqual:@"windows"]) {
        NSMutableString* out = [NSMutableString stringWithFormat:@"ok %lu %.0f %.0f %.0f %.0f %d %d %d",
            (unsigned long)gSeamWindows.count, gSeamVisible.origin.x, gSeamVisible.origin.y,
            gSeamVisible.size.width, gSeamVisible.size.height, gSeamScreenW, gSeamScreenH,
            NSApp.isActive ? 1 : 0];
        for (QNSeamWindow* window in gSeamWindows.allValues) {
            NSRect frame = window.frame;
            CGRect guest = window.guestBounds;
            [out appendFormat:@"\n%d %.1f %.1f %.1f %.1f %d %.0f %.0f %.0f %.0f\t%@", window.token,
                frame.origin.x, frame.origin.y, frame.size.width, frame.size.height,
                window.isKeyWindow ? 1 : 0, guest.origin.x, guest.origin.y,
                guest.size.width, guest.size.height, window.title];
        }
        return out;
    }
    if ([command isEqual:@"picture"] && words.count >= 3) {
        QNSeamWindow* window = (QNSeamWindow*)gSeamWindows[@(words[1].intValue)];
        CGImageRef picture = (__bridge CGImageRef)window.contentView.layer.contents;
        if (picture == NULL)
            return @"no picture";
        size_t w = CGImageGetWidth(picture), h = CGImageGetHeight(picture);
        NSMutableData* rgba = [NSMutableData dataWithLength:w * h * 4];
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef context = CGBitmapContextCreate(rgba.mutableBytes, w, h, 8, w * 4, space,
            kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
        CGColorSpaceRelease(space);
        if (context == NULL)
            return @"no context";
        CGContextDrawImage(context, CGRectMake(0, 0, w, h), picture);
        // and the window's own pixels over what is covered (0095)
        CALayer* own = window.pixelsLayer;
        NSSize size = window.contentView.bounds.size;
        if (own != nil && !own.hidden && own.contents != nil && size.width > 0 && size.height > 0) {
            double px = w / size.width, py = h / size.height;
            CGContextSaveGState(context);
            CGContextScaleCTM(context, px, py);
            CGContextTranslateCTM(context, own.frame.origin.x, own.frame.origin.y);
            CGPathRef path = ((CAShapeLayer*)own.mask).path;
            if (path != NULL) {
                CGContextAddPath(context, path);
                CGContextClip(context);
            }
            CGContextDrawImage(context, CGRectMake(0, 0, own.frame.size.width, own.frame.size.height),
                (__bridge CGImageRef)own.contents);
            CGContextRestoreGState(context);
        }
        CGContextRelease(context);
        NSMutableData* ppm = [[[NSString stringWithFormat:@"P6\n%zu %zu\n255\n", w, h]
            dataUsingEncoding:NSASCIIStringEncoding] mutableCopy];
        const uint8_t* pixel = rgba.bytes;
        for (size_t i = 0; i < w * h; i++)
            [ppm appendBytes:pixel + i * 4 length:3];
        return [ppm writeToFile:words[2] atomically:YES]
            ? [NSString stringWithFormat:@"ok %zux%zu", w, h] : @"no";
    }
    if ([command isEqual:@"pixels"] && words.count >= 2) {
        QNSeamWindow* window = (QNSeamWindow*)gSeamWindows[@(words[1].intValue)];
        if (window == nil)
            return @"no such window";
        CGImageRef image = (__bridge CGImageRef)window.pixels;
        return [NSString stringWithFormat:@"ok %d %d %@", window.covered ? 1 : 0,
            window.pixelsLayer != nil && !window.pixelsLayer.hidden ? 1 : 0,
            image != NULL ? [NSString stringWithFormat:@"%zux%zu", CGImageGetWidth(image),
                CGImageGetHeight(image)] : @"none"];
    }
    if ([command isEqual:@"click"] && words.count >= 3 && gSeamScreenW > 1) {
        [NSApp activateIgnoringOtherApps:YES];     // as a click on a Mac window does
        long x = lround(words[1].doubleValue * 0x7fff / (gSeamScreenW - 1));
        long y = lround(words[2].doubleValue * 0x7fff / (gSeamScreenH - 1));
        NSString* at = [NSString stringWithFormat:
            @"{\"type\":\"abs\",\"data\":{\"axis\":\"x\",\"value\":%ld}},"
            @"{\"type\":\"abs\",\"data\":{\"axis\":\"y\",\"value\":%ld}}", x, y];
        SeamSendEvents(at);
        SeamSendEvents([at stringByAppendingString:
            @",{\"type\":\"btn\",\"data\":{\"down\":true,\"button\":\"left\"}}"]);
        SeamSendEvents([at stringByAppendingString:
            @",{\"type\":\"btn\",\"data\":{\"down\":false,\"button\":\"left\"}}"]);
        return @"ok";
    }
    if ([command isEqual:@"dock"] || [command isEqual:@"dockpick"]) {
        NSMenu* menu = DockMenu(NSApp.delegate, @selector(applicationDockMenu:), NSApp);
        if ([command isEqual:@"dockpick"]) {
            NSInteger n = words.count >= 2 ? words[1].integerValue : -1;
            if (n < 0 || n >= menu.numberOfItems)
                return @"no such item";
            NSMenuItem* item = [menu itemAtIndex:n];
            [NSApp sendAction:item.action to:item.target from:item];
            return @"ok";
        }
        NSImage* icon = NSApp.applicationIconImage;
        BOOL own = !gSeamOn || gSeamFrontApp == nil
            || ![gSeamIcons[gSeamFrontApp] isKindOfClass:[NSImage class]];
        NSMutableString* out = [NSMutableString stringWithFormat:@"ok %@ %@ %ld",
            gSeamFrontApp ?: @"-", own ? @"none" : [NSString stringWithFormat:@"%.0fx%.0f",
                icon.size.width, icon.size.height], (long)menu.numberOfItems];
        for (NSMenuItem* item in menu.itemArray)
            [out appendFormat:@"\n%ld %ld %ld %@", (long)item.tag, (long)item.indentationLevel,
                (long)item.state, item.title];
        return out;
    }
    if ([command isEqual:@"damage"]) {
        NSView* view = SeamQemuWindow().contentView;
        NSRect frame = view != nil && gViewFrame != NULL
            ? ((NSRect (*)(id, SEL))gViewFrame)(view, @selector(frame)) : NSZeroRect;
        return [NSString stringWithFormat:@"ok %lu %.0f %.0f", gDamageCalls, gDamageArea,
            frame.size.width * frame.size.height];
    }
    if ([command isEqual:@"inputsource"] && words.count >= 2) {
        NSString* lines = InputSourceChanged(words[1], words.count >= 3 ? words[2] : @"");
        return lines != nil
            ? [@"ok " stringByAppendingString:[[lines stringByTrimmingCharactersInSet:
                  NSCharacterSet.newlineCharacterSet] stringByReplacingOccurrencesOfString:@"\n"
                                                                               withString:@";"]]
            : @"no input source RenkuOS knows";
    }
    if ([command isEqual:@"cpu"]) {
        struct rusage usage;
        getrusage(RUSAGE_SELF, &usage);
        return [NSString stringWithFormat:@"ok %.3f %.3f",
            usage.ru_utime.tv_sec + usage.ru_utime.tv_usec / 1e6,
            usage.ru_stime.tv_sec + usage.ru_stime.tv_usec / 1e6];
    }
    return @"no such command";
}

static void SetUpTestHook(void) {
    const char* path = getenv("QEMU_NOTCH_TEST");
    if (path == NULL || *path == '\0')
        return;
    int listener = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    strlcpy(address.sun_path, path, sizeof(address.sun_path));
    unlink(path);
    if (listener < 0 || bind(listener, (struct sockaddr*)&address, sizeof(address)) != 0
        || listen(listener, 4) != 0) {
        fprintf(stderr, "qemu-notch: no test socket at %s\n", path);
        return;
    }
    [NSThread detachNewThreadWithBlock:^{
        while (true) {
            int fd = accept(listener, NULL, NULL);
            if (fd < 0)
                continue;
            FILE* in = fdopen(fd, "r+");
            char* line = NULL;
            size_t capacity = 0;
            while (getline(&line, &capacity, in) > 0) {
                NSString* text = [[NSString stringWithUTF8String:line]
                    stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
                __block NSString* answer;
                dispatch_sync(dispatch_get_main_queue(), ^{ answer = TestCommand(text); });
                fprintf(in, "%s\n", answer.UTF8String);
                fflush(in);
            }
            free(line);
            fclose(in);
        }
    }];
}

__attribute__((constructor)) static void Init(void) {
    // Only in QEMU, and not in what QEMU starts: the guest's key channel
    // runs cat through libslirp with QEMU's environment, and where macOS
    // does not strip DYLD_ variables (SIP off, a cat from Homebrew) this
    // dylib came up in it and its messages went to the guest before the keys
    unsetenv("DYLD_INSERT_LIBRARIES");
    if (strncmp(getprogname(), "qemu-system", 11) != 0)
        return;
    // Without a window (--headless) the dylib is loaded for RenkuMadvise,
    // which works through __interpose whatever Init does, and the clipboard.
    SetUpClipboard();
    const char* headless = getenv("QEMU_NOTCH_HEADLESS");
    if (headless != NULL && strcmp(headless, "1") == 0)
        return;

    gNoNap = [[NSProcessInfo processInfo]
        beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
                                 | NSActivityLatencyCritical
                          reason:@"virtual machine"];

    Class controller = objc_getClass("QemuCocoaAppController");
    Method terminate = controller
        ? class_getInstanceMethod(controller, @selector(applicationShouldTerminate:)) : NULL;
    if (terminate != NULL)
        gShouldTerminate = method_setImplementation(terminate, (IMP)ShouldTerminate);
    else
        fprintf(stderr, "qemu-notch: no -[QemuCocoaAppController applicationShouldTerminate:]\n");

    SetUpDropping();
    SetUpScrolling();
    SetUpSeamless();
    SetUpInputSource();
    SetUpTestHook();

    const char* disable = getenv("QEMU_NOTCH_DISABLE");
    if (disable != NULL && strcmp(disable, "1") == 0)
        return;

    Class window = [NSWindow class];
    gSetContentSize = method_setImplementation(
        class_getInstanceMethod(window, @selector(setContentSize:)),
        (IMP)SetContentSize);
    gSetContentAspectRatio = method_setImplementation(
        class_getInstanceMethod(window, @selector(setContentAspectRatio:)),
        (IMP)SetContentAspectRatio);

    const char* panel = getenv("QEMU_NOTCH_SIZE");
    int w = 0, h = 0;
    if (panel != NULL && sscanf(panel, "%dx%d", &w, &h) == 2 && w > 0 && h > 0)
        gSize = NSMakeSize(w, h);
    const char* points = getenv("QEMU_NOTCH_POINTS");
    gPoints = points != NULL && strcmp(points, "1") == 0;
    const char* follow = getenv("QEMU_NOTCH_FOLLOW");
    gFollowDisplay = gSize.width > 0 && follow != NULL && strcmp(follow, "1") == 0;
    const char* guestScale = getenv("QEMU_NOTCH_GUEST_SCALE");
    if (guestScale != NULL && atoi(guestScale) >= 1 && atoi(guestScale) <= 4)
        gGuestScale = atoi(guestScale);

    InstallSizing();
    const char* displays = getenv("QEMU_NOTCH_DISPLAYS");
    gSpanOff = displays != NULL && strcmp(displays, "1") == 0;
    SetUpSpan();

    NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
    if (getenv("QEMU_NOTCH_QMP") != NULL) {
        // full-screen=on is ignored while the app is not active, and an app
        // started in the background cannot activate itself; enter full screen
        // when it is first brought forward. The guest waits for that, 30 s at
        // most.
        [center addObserverForName:NSApplicationDidBecomeActiveNotification object:nil
                             queue:nil
                        usingBlock:^(NSNotification* note) {
                            if (gOverlay != nil || gStarted)
                                return;
                            for (NSWindow* window in NSApp.windows) {
                                if ([window.contentView isKindOfClass:objc_getClass("QemuCocoaView")]
                                    && (window.styleMask & NSWindowStyleMaskFullScreen) == 0) {
                                    [window toggleFullScreen:nil];
                                    break;
                                }
                            }
                        }];
        [center addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil
                             queue:nil
                        usingBlock:^(NSNotification* note) {
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC),
                                dispatch_get_main_queue(), ^{ StartGuest(); });
                        }];
    }
    [center addObserverForName:NSWindowDidEnterFullScreenNotification object:nil queue:nil
                    usingBlock:^(NSNotification* note) { EnterOverlay(note.object); }];
    [center addObserverForName:NSWindowWillExitFullScreenNotification object:nil queue:nil
                    usingBlock:^(NSNotification* note) { LeaveOverlay(note.object); }];
    // QEMU's window's size before full screen, and back to it after
    [center addObserverForName:NSWindowWillEnterFullScreenNotification object:nil queue:nil
                    usingBlock:^(NSNotification* note) {
                        NSWindow* window = note.object;
                        if ([window.contentView isKindOfClass:objc_getClass("QemuCocoaView")])
                            gWindowedSize = ContentSize(window);
                    }];
    [center addObserverForName:NSWindowDidExitFullScreenNotification object:nil queue:nil
                    usingBlock:^(NSNotification* note) {
                        NSWindow* window = note.object;
                        // after QEMU's own windowDidExitFullScreen: resizeWindow
                        dispatch_async(dispatch_get_main_queue(), ^{
                            if ([window.contentView isKindOfClass:objc_getClass("QemuCocoaView")])
                                RestoreWindowed(window, window.contentView);
                        });
                    }];
    [center addObserverForName:NSWindowDidResizeNotification object:nil queue:nil
                    usingBlock:^(NSNotification* note) {
                        if (IsOverlay(note.object)) Refresh(gView);
                    }];
    // another display (see "Another display" at the top)
    [center addObserverForName:NSWindowDidChangeScreenNotification object:nil queue:nil
                    usingBlock:^(NSNotification* note) {
                        if (gOverlay != nil && (note.object == gOverlay
                                || note.object == gOverlay.fullScreenWindow)) {
                            FollowDisplay();
                            SpanUpdate();
                        }
                    }];
    [center addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil
                         queue:nil
                    usingBlock:^(NSNotification* note) {
                        // after macOS has moved the windows
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2),
                            dispatch_get_main_queue(), ^{
                                FollowDisplay();
                                SpanUpdate();
                            });
                    }];
    // QEMU releases held keys and the mouse grab when its window loses focus.
    [center addObserverForName:NSWindowDidResignKeyNotification object:nil queue:nil
                    usingBlock:^(NSNotification* note) {
                        if (!IsOverlay(note.object)) return;
                        id<NSWindowDelegate> delegate = gOverlay.fullScreenWindow.delegate;
                        if ([delegate respondsToSelector:@selector(windowDidResignKey:)])
                            [delegate windowDidResignKey:note];
                    }];
    // Coming back to the Space activates the full-screen window; hand focus on.
    [center addObserverForName:NSWindowDidBecomeKeyNotification object:nil queue:nil
                    usingBlock:^(NSNotification* note) {
                        if (gOverlay != nil && note.object == gOverlay.fullScreenWindow)
                            [gOverlay makeKeyAndOrderFront:nil];
                    }];
    if (gSize.width > 0)
        fprintf(stderr, "qemu-notch: full screen proposes %dx%d pixels\n", w, h);
}
