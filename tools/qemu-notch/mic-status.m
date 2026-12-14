// Prints whether macOS lets this process's responsible app (the Terminal,
// or whatever started run-qemu-renku-arm64.sh -- the app QEMU's own access
// is judged by too) use the microphone: authorized, denied, restricted or
// undetermined. Asking for the status never asks the user; the launcher
// gives the guest a microphone only when it is authorized, since QEMU
// does not start at all when CoreAudio refuses it the input side.
// With --ask (RENKU_MIC=1), it asks: macOS shows its dialog once, and
// this waits for the answer.
#import <AVFoundation/AVFoundation.h>

int main(int argc, char** argv) {
    if (argc > 1 && strcmp(argv[1], "--ask") == 0) {
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [AVCaptureDevice requestAccessForMediaType:AVMediaTypeAudio
                                 completionHandler:^(BOOL granted) {
            dispatch_semaphore_signal(done);
        }];
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC));
    }
    switch ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio]) {
        case AVAuthorizationStatusAuthorized: puts("authorized"); break;
        case AVAuthorizationStatusDenied: puts("denied"); break;
        case AVAuthorizationStatusRestricted: puts("restricted"); break;
        default: puts("undetermined"); break;
    }
    return 0;
}
