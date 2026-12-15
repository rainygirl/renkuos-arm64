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
#import <objc/runtime.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdatomic.h>
#include <sys/mman.h>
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
static void SetContentSize(NSWindow* self, SEL _cmd, NSSize size) {
    if (IsOverlay(self)) {
        [self setFrame:ScreenFrame(self) display:YES];
        return;
    }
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
static BOOL Proposing(NSWindow* window) {
    return gInUIInfo > 0 && gSize.width > 0 && IsOverlay(window);
}

static NSSize ProposedSize(NSWindow* window) {
    if (!gPoints)
        return gSize;
    CGFloat scale = window.backingScaleFactor > 0 ? window.backingScaleFactor : 1;
    return NSMakeSize(gSize.width / scale, gSize.height / scale);
}

static NSRect ViewFrame(NSView* self, SEL _cmd) {
    NSRect frame = ((NSRect (*)(id, SEL))gViewFrame)(self, _cmd);
    if (Proposing(self.window))
        frame.size = ProposedSize(self.window);
    return frame;
}

static NSRect ScreenFrameOverride(NSScreen* self, SEL _cmd) {
    NSRect frame = ((NSRect (*)(id, SEL))gScreenFrame)(self, _cmd);
    if (gOverlay != nil && Proposing(gOverlay) && self == gOverlay.screen)
        frame.size = ProposedSize(gOverlay);
    return frame;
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
    // the guest's first look at the display is the panel's size
    StartGuest();
}

static void LeaveOverlay(NSWindow* full) {
    if (gOverlay == nil)
        return;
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

static BOOL PerformDragOperation(NSView* self, SEL _cmd, id<NSDraggingInfo> info) {
    NSArray<NSURL*>* files = [info.draggingPasteboard readObjectsForClasses:@[[NSURL class]]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (files.count == 0)
        return NO;
    // where, as fractions of the view, which shows the guest's whole screen
    NSPoint point = [self convertPoint:info.draggingLocation fromView:nil];
    NSRect bounds = self.bounds;
    double x = bounds.size.width > 0 ? point.x / bounds.size.width : -1;
    double y = bounds.size.height > 0 ? point.y / bounds.size.height : -1;
    if (!self.isFlipped && y >= 0)
        y = 1 - y;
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
    return YES;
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
    // files copied in the Finder: their names and icons are not the point
    if ([types containsObject:NSPasteboardTypeFileURL])
        return items;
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
        if (text == nil && png == nil)
            return;
        NSPasteboard* board = gClipBoard;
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
            if (length > kClipMax) {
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
    [NSThread detachNewThreadWithBlock:^{ ClipRead(fd); }];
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

__attribute__((constructor)) static void Init(void) {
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

    Class view = objc_getClass("QemuCocoaView");
    Method update = view ? class_getInstanceMethod(view, @selector(updateUIInfoLocked)) : NULL;
    if (update != NULL) {
        gUpdateUIInfoLocked = method_setImplementation(update, (IMP)UpdateUIInfoLocked);
        // An override on QemuCocoaView alone, not on every NSView.
        Method frame = class_getInstanceMethod([NSView class], @selector(frame));
        gViewFrame = method_getImplementation(frame);
        class_addMethod(view, @selector(frame), (IMP)ViewFrame, method_getTypeEncoding(frame));
        gScreenFrame = method_setImplementation(
            class_getInstanceMethod([NSScreen class], @selector(frame)),
            (IMP)ScreenFrameOverride);
    } else {
        fprintf(stderr, "qemu-notch: no -[QemuCocoaView updateUIInfoLocked]\n");
    }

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
    [center addObserverForName:NSWindowDidResizeNotification object:nil queue:nil
                    usingBlock:^(NSNotification* note) {
                        if (IsOverlay(note.object)) Refresh(gView);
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
