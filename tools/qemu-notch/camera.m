// The Mac's camera for RenkuOS (arm64-patch 0111, "Mac Camera").
//
//   camera --status   prints whether macOS lets this process's responsible
//                     app (the Terminal, or whatever started the launcher --
//                     QEMU's, too) use the camera: authorized, denied,
//                     restricted or undetermined. Never asks.
//   camera --ask      asks: macOS shows its dialog once (RENKU_CAMERA=1)
//   camera            one connection of the guest's: QEMU starts this for
//                     each connection to 10.0.2.100:2287 (guestfwd), with
//                     the connection as stdin and stdout.
//
// The connection (MacCameraNode.cpp in 0111 is the other end):
//   guest: "RENKU-CAMERA 1 <width> <height> <frames per second>\n"
//   this:  "RENKU-CAMERA 1 <width> <height> yuyv mac\n", then frames, each
//          "FRAM", its size (32 bits, little endian) and width*height YUYV
//          pixels (Y0 Cb Y1 Cr, BT.601 video range);
//          or "RENKU-CAMERA 0 <why not>\n", and it ends.
// The camera is on while the guest stays connected: it ends when the guest
// hangs up. It never asks macOS for the camera itself: without it already
// allowed, it answers "RENKU-CAMERA 0" and ends (the launcher only forwards
// the port to this when the camera is allowed, but a permission taken back
// meanwhile must not bring up a dialog either).
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <signal.h>
#include <unistd.h>

static const char* StatusName(AVAuthorizationStatus status) {
    switch (status) {
        case AVAuthorizationStatusAuthorized: return "authorized";
        case AVAuthorizationStatusDenied: return "denied";
        case AVAuthorizationStatusRestricted: return "restricted";
        default: return "undetermined";
    }
}

static bool WriteAll(const void* data, size_t size) {
    const uint8_t* at = data;
    while (size > 0) {
        ssize_t n = write(STDOUT_FILENO, at, size);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        at += n;
        size -= (size_t)n;
    }
    return true;
}

static void Refuse(const char* why) {
    char line[200];
    int n = snprintf(line, sizeof(line), "RENKU-CAMERA 0 %s\n", why);
    WriteAll(line, (size_t)n);
    exit(0);
}

@interface Streamer : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate>
@property (nonatomic) uint32_t width;
@property (nonatomic) uint32_t height;
@end

@implementation Streamer {
    uint8_t* _frame;
    bool _toldHeader;
}

- (void)captureOutput:(AVCaptureOutput*)output
    didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
           fromConnection:(AVCaptureConnection*)connection {
    CVImageBufferRef image = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (image == NULL) return;
    OSType format = CVPixelBufferGetPixelFormatType(image);
    // 'yuvs' is Y0 Cb Y1 Cr; '2vuy' is Cb Y0 Cr Y1
    if (format != kCVPixelFormatType_422YpCbCr8_yuvs
        && format != kCVPixelFormatType_422YpCbCr8) return;
    if (CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess)
        return;
    const uint8_t* base = CVPixelBufferGetBaseAddress(image);
    size_t srcRow = CVPixelBufferGetBytesPerRow(image);
    size_t srcW = CVPixelBufferGetWidth(image), srcH = CVPixelBufferGetHeight(image);
    uint32_t w = self.width, h = self.height;
    size_t size = (size_t)w * h * 2;
    if (_frame == NULL) _frame = malloc(size);
    if (base != NULL && _frame != NULL && srcW >= 2 && srcH >= 1) {
        bool swap = format == kCVPixelFormatType_422YpCbCr8;
        for (uint32_t y = 0; y < h; y++) {
            const uint8_t* row = base + (size_t)((uint64_t)y * srcH / h) * srcRow;
            uint8_t* out = _frame + (size_t)y * w * 2;
            for (uint32_t x = 0; x < w; x += 2, out += 4) {
                // the pair of pixels x, x+1 shares one Cb and Cr
                size_t sx = (size_t)((uint64_t)x * srcW / w) & ~(size_t)1;
                const uint8_t* p = row + sx * 2;
                if (swap) {
                    out[0] = p[1]; out[1] = p[0]; out[2] = p[3]; out[3] = p[2];
                } else {
                    memcpy(out, p, 4);
                }
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
    if (base == NULL || _frame == NULL) return;

    if (!_toldHeader) {
        char line[100];
        int n = snprintf(line, sizeof(line), "RENKU-CAMERA 1 %u %u yuyv mac\n", w, h);
        if (!WriteAll(line, (size_t)n)) exit(0);
        _toldHeader = true;
    }
    uint8_t head[8] = { 'F', 'R', 'A', 'M', size & 0xff, (size >> 8) & 0xff,
        (size >> 16) & 0xff, (size >> 24) & 0xff };
    // a guest that hung up ends this, and with it the camera
    if (!WriteAll(head, sizeof(head)) || !WriteAll(_frame, size)) exit(0);
}

@end

static void Stream(void) {
    signal(SIGPIPE, SIG_IGN);

    // the guest's request: one line
    char line[160];
    size_t used = 0;
    while (used + 1 < sizeof(line)) {
        char c;
        ssize_t n = read(STDIN_FILENO, &c, 1);
        if (n <= 0) exit(0);
        if (c == '\n') break;
        line[used++] = c;
    }
    line[used] = '\0';
    unsigned width = 640, height = 480, rate = 30;
    if (sscanf(line, "RENKU-CAMERA 1 %u %u %u", &width, &height, &rate) < 2)
        Refuse("request not understood");
    if (width < 2 || height < 1 || width > 1920 || height > 1080)
        width = 640, height = 480;
    width &= ~1u;
    if (rate < 1 || rate > 60) rate = 30;

    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo]
        != AVAuthorizationStatusAuthorized)
        Refuse("not allowed (System Settings > Privacy & Security > Camera)");
    AVCaptureDevice* device = [AVCaptureDevice defaultDeviceWithMediaType:AVMediaTypeVideo];
    if (device == nil) Refuse("no camera");

    NSError* error = nil;
    AVCaptureDeviceInput* input = [AVCaptureDeviceInput deviceInputWithDevice:device error:&error];
    if (input == nil) Refuse("the camera did not open");
    AVCaptureSession* session = [[AVCaptureSession alloc] init];
    [session beginConfiguration];
    NSString* preset = width <= 640 && height <= 480 ? AVCaptureSessionPreset640x480
        : width <= 1280 && height <= 720 ? AVCaptureSessionPreset1280x720
        : AVCaptureSessionPresetHigh;
    if ([session canSetSessionPreset:preset]) session.sessionPreset = preset;
    if (![session canAddInput:input]) Refuse("the camera did not open");
    [session addInput:input];

    AVCaptureVideoDataOutput* output = [[AVCaptureVideoDataOutput alloc] init];
    output.alwaysDiscardsLateVideoFrames = YES;
    // the size asked for, scaled by AVFoundation (the delegate scales what
    // still differs)
    output.videoSettings = @{
        (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_422YpCbCr8_yuvs),
        (id)kCVPixelBufferWidthKey: @(width),
        (id)kCVPixelBufferHeightKey: @(height),
    };
    Streamer* streamer = [[Streamer alloc] init];
    streamer.width = width;
    streamer.height = height;
    dispatch_queue_t queue = dispatch_queue_create("renku.camera", DISPATCH_QUEUE_SERIAL);
    [output setSampleBufferDelegate:streamer queue:queue];
    if (![session canAddOutput:output]) Refuse("the camera did not open");
    [session addOutput:output];
    [session commitConfiguration];

    // the rate asked for, where the camera has it
    if ([device lockForConfiguration:nil]) {
        CMTime duration = CMTimeMake(1, (int32_t)rate);
        for (AVFrameRateRange* range in device.activeFormat.videoSupportedFrameRateRanges) {
            if (range.minFrameRate <= rate && rate <= range.maxFrameRate) {
                device.activeVideoMinFrameDuration = duration;
                break;
            }
        }
        [device unlockForConfiguration];
    }
    [session startRunning];
    if (!session.running) Refuse("the camera did not start");

    // the guest hanging up ends this (stdin is the same connection)
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        char buffer[256];
        while (true) {
            ssize_t n = read(STDIN_FILENO, buffer, sizeof(buffer));
            if (n == 0 || (n < 0 && errno != EINTR)) exit(0);
        }
    });
    dispatch_main();
}

int main(int argc, char** argv) {
    @autoreleasepool {
        if (argc > 1 && strcmp(argv[1], "--status") == 0) {
            puts(StatusName([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo]));
            return 0;
        }
        if (argc > 1 && strcmp(argv[1], "--ask") == 0) {
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            [AVCaptureDevice requestAccessForMediaType:AVMediaTypeVideo
                                     completionHandler:^(BOOL granted) {
                dispatch_semaphore_signal(done);
            }];
            dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC));
            puts(StatusName([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo]));
            return 0;
        }
        Stream();
    }
    return 0;
}
