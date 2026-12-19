# OpenGL acceleration through virtio-gpu (virgl) -- plan

Goal: OpenGL in a RenkuOS guest (GLTeapot, games, later WebKit's
compositing) drawn by the Mac's GPU. The guest's Mesa turns GL into
Gallium command streams; the virtio-gpu device carries them to the host;
virglrenderer in QEMU replays them on the host's GL, which on a Mac is
ANGLE over Metal.

```
 guest app (BGLView) -> libGL (Haiku's GL kit) -> Mesa hgl frontend
   -> Mesa virgl gallium driver -> virgl winsys for Haiku (new)
   -> /dev/graphics/virtio_gpu_* ioctls (new, kernel) -> virtqueue
 host: QEMU virtio-gpu-gl-pci -> virglrenderer -> libepoxy -> ANGLE (EGL/GLES)
   -> Metal ; the scanout shown by QEMU's cocoa display (gl=es)
```

Nothing of this exists on either side today: Homebrew's QEMU has no
`virtio-gpu-gl` device, upstream QEMU has no OpenGL display on macOS at all,
and Haiku has neither the 3D half of the virtio-gpu protocol in its driver
nor a virgl winsys in its Mesa.

## The host: a QEMU of our own

### What exists

- Upstream QEMU (11.1 included) builds `virtio-gpu-gl-pci` only with a GL
  display; on macOS, cocoa has none and `egl-headless`/`dbus` need GBM.
  Upstreaming is stalled on a libepoxy change (qemu-devel, Dec 2025).
- Akihiko Odaki maintains the working stack in public:
  <https://github.com/akihikodaki/v> -- QEMU 11.0.0 plus one commit, "Support
  Virgil 3D renderer on macOS" (`-display cocoa,gl=es` renders into a
  CAMetalLayer through ANGLE's EGL; `gl=core` uses OpenGL.framework, "unstable"
  by the author's own account), virglrenderer and libepoxy branches `v`
  (ANGLE's EGL platform), and ANGLE branch `v` (Metal backend fixes). UTM
  carries parts of the same work. This is the only cocoa GL path there is,
  and the notch dylib, seamless and the rest of the launcher live on cocoa, so
  SDL/gtk/SPICE displays are out.
- Venus (Vulkan over MoltenVK) and gfxstream/rutabaga were considered:
  both need a Vulkan driver in the guest and Zink on top of it for GL; Haiku
  has neither a Vulkan loader for a paravirtual device nor a DRM-like kernel
  interface for one. virgl needs only a Gallium driver, which Mesa has.

### Choice

Build Odaki's stack, pinned, on a macOS runner (`.github/workflows/qemu-virgl.yml`,
`tools/qemu-virgl/build.sh`):

| piece          | repository                          | pin |
|----------------|-------------------------------------|-----|
| QEMU           | akihikodaki/qemu (11.0.0 + virgl on macOS) | `29d25d77c771ecd9a9b901aa631d19ad4a886b77` |
| virglrenderer  | akihikodaki/virglrenderer branch `v` | `619f0a056a4c13b9e57a5d6f9de426f2bf7069db` |
| libepoxy       | akihikodaki/libepoxy branch `v`      | `923f67e8064687aaa7aa0a4fd064c6e4782ca985` |
| ANGLE          | akihikodaki/angle (`v` repo's pin)   | `b4f38bcd8f6366c11546e12849b823cdcaa134ba` |
| depot_tools    | chromium depot_tools                 | `06b875921815b3d28e6f739b2f31138a233c53bd` |

(The `v` repository's latest pins for virglrenderer and libepoxy are no
longer fetchable from GitHub; the `v` branch heads above are the newest
that are.) Our own patches on top live in `tools/qemu-virgl/patches/`:

- `0001-cocoa-pixman-image-for-the-notch-dylib`: the fork drops
  QemuCocoaView's `pixman_image` ivar, which the dylib's seamless mode reads;
  keep one, pointing at the current 2D surface.

Third-party libraries (glib, pixman, libslirp, libusb, ...) come from the
runner's Homebrew and are copied into the bundle with their install names
rewritten (`@loader_path/../lib`), then the binaries are re-signed ad hoc
with QEMU's hvf entitlement. The result is a tarball,
`qemu-virgl-macos-arm64.tar.gz`: `bin/qemu-system-aarch64`, `qemu-img`,
`qemu-io`, `lib/` (ANGLE's libEGL/libGLESv2, libepoxy, virglrenderer, the
Homebrew ones), `share/qemu/` (firmware, keymaps) and `SOURCES` (every
commit and patch, for the GPL's source offer), and `LICENSES/` (each
part's license: QEMU, virglrenderer, libepoxy, ANGLE and the third_party
code gn says it builds in, each Homebrew library's). Each release publishes
it (the Release workflow takes the newest QEMU with virgl run on main that
passed, else the release before's), signed in the same `SHA256SUMS` as the
images; the launcher fetches it from there with virgl (the default on a
Mac with QEMU's window; `qemu-renkuos.sh --gpu 2d` turns it off), through `tools/qemu-virgl/fetch.sh`, and
`tests/virgl-fetch.sh` (Build ISO's virgl-e2e) checks that path.

### The launcher

`RENKU_GPU=virgl`, or `auto` -- the default since 2026-12-19, virgl on a Mac
with QEMU's window (not `--headless`, `--install`, `--bridged`, Linux, or a
`RENKU_QEMU_DIR` of one's own), after the whole window test passed with it
(Build ISO runs 50429797436 and 50447216787, `virgl_full`):

- the QEMU is taken from `RENKU_QEMU_DIR` (an unpacked tarball), else
  `$DIR/qemu-virgl/`; its `bin/` goes first on `PATH` for the whole run so
  `qemu-img`/`qemu-io`/`-accel help` and the rest agree with it, and its
  `share/qemu` firmware is preferred;
- two GPUs: the usual `virtio-gpu-pci` first, for the screen, and
  `virtio-gpu-gl-pci` after it, for 3D alone; `-display cocoa,...,gl=es`
  (`RENKU_GPU_GL=core` for OpenGL.framework);
- `--headless` keeps `virtio-gpu-pci` (there is no headless GL display on
  macOS) and says so; so does a missing virgl QEMU: the run never fails for
  want of it;
- virgl that does not get RenkuOS to its desktop -- QEMU quits before the
  guest boots, the boot watchdog sees a hang, or renku_windows lists no
  window within `RENKU_GPU_DESKTOP_WAIT` (240 s; the guest is shut down
  first) -- is started again, once, in 2D, the launcher saying why
  (`RENKU_GPU_TEST_FAIL=gl|desktop` makes either happen, for window-e2e);
- what it costs: no saved session (QEMU's virgl device blocks migration),
  so quitting shuts RenkuOS down. A session saved in 2D is picked up in 2D
  once (auto), and that run saves none.

Why two devices: a guest that negotiates `VIRTIO_GPU_F_VIRGL` on a device
has every resource of that device made by virglrenderer, and its scanout
reaches QEMU's console as a GL texture (`dpy_gl_scanout_texture`), not a 2D
surface. QMP screendump, seamless (the dylib reads the console's pixman
image) and the damage rectangles all see the 2D surface only, and app_server's
screen would cost a texture upload per frame. With the screen on a 2D device
of its own nothing about the desktop changes: QEMU's window shows the first
console, app_server opens the first device (the lower PCI slot), and a 3D
client opens the second. The unchanged guest simply never uses the second
device, so milestone 1 is verified with today's ISO.

In GL mode the fork's cocoa redraws whole frames; our patch still passes each
update's rectangle to `setNeedsDisplayInRect:` and keeps `pixman_image`, so
the dylib's damage measure and seamless work as with Homebrew's QEMU.

## The guest

### Kernel: 3D in virtio_gpu (`0114-virtio-gpu-virgl.patch`)

In `src/add-ons/kernel/drivers/graphics/virtio/`:

- negotiate `VIRTIO_GPU_F_VIRGL` (and keep EDID); read `num_capsets` from the
  config space; `GET_CAPSET_INFO`/`GET_CAPSET` for capset 1/2 (VIRGL/VIRGL2);
- commands: `CTX_CREATE/DESTROY`, `CTX_ATTACH/DETACH_RESOURCE`,
  `RESOURCE_CREATE_3D`, `TRANSFER_TO_HOST_3D`, `TRANSFER_FROM_HOST_3D`,
  `SUBMIT_3D`, `RESOURCE_UNREF`, with fences (`VIRTIO_GPU_FLAG_FENCE`), sent
  through scatter-gather from a per-call buffer (the 1-page command buffer is
  too small for command streams);
- an ioctl interface modelled on Linux's `virtgpu_drm.h`, so Mesa's
  `virgl_drm_winsys.c` ports with the least change: `GETPARAM`, `GET_CAPS`,
  `CONTEXT_INIT` (one context per open handle), `RESOURCE_CREATE` (returns a
  handle = resource id, backing pages in an area), `MAP` (returns the area id;
  the caller `clone_area`s it -- Haiku's mmap), `EXECBUFFER` (with a fence),
  `TRANSFER_TO_HOST`, `TRANSFER_FROM_HOST`, `WAIT`, `RESOURCE_INFO`,
  `RESOURCE_UNREF`. Header in `headers/private/graphics/virtio/virtio_gpu_3d.h`;
  every resource belongs to the handle that made it and goes with it on close;
- app_server's own 2D scanout path is untouched. A device that offers
  `VIRTIO_GPU_F_VIRGL` refuses a display open (`/dev/graphics/virtio/N`) when
  another virtio-gpu device is there, so app_server, which tries the next
  device on failure, always ends on the 2D one; 3D clients open
  `/dev/misc/virgl/N`, published only for devices offering virgl, which never
  sets up a display.

Test: `virgl_probe`, a small command-line tool on the image (built from
`src/tests/` or `src/bin/`), which opens the device, prints the capsets,
creates a context, creates a 3D render-target resource, submits a command
buffer that clears it to a colour (`VIRGL_CCMD_CLEAR`, encoded by hand),
reads it back with `TRANSFER_FROM_HOST_3D` and checks the pixel. CI: a job on
the macOS runner (the only place with a virgl QEMU) boots the ISO from
build.yml with `RENKU_GPU=virgl` and runs `virgl_probe` over ssh. Without the
virgl device it must exit "no 3D" cleanly, which the Linux boot-smoke job
checks.

### Mesa: virgl for Haiku

- The image's Mesa comes prebuilt from the RenkuPorts/HaikuPorts arm64
  repository (`mesa`, `mesa_devel`; its software renderer is the `hgl`
  frontend + llvmpipe/softpipe as an add-on in `add-ons/opengl/`).
- New: `src/gallium/winsys/virgl/haiku/` (from `virgl/drm`, the ioctls above,
  `clone_area` instead of mmap, fences from `WAIT`), and a target that builds
  the virgl driver as a second GL renderer add-on next to the software one,
  presenting through the hgl frontend: render on the host, read the colour
  buffer back (`TRANSFER_FROM_HOST_3D`) into the BGLView's bitmap. Readback is
  the simple and safe first step; zero-copy presentation would need
  app_server to scan out a host resource and is later work, if ever.
- Selection: the virgl renderer loads only when the device offers 3D, and
  falls back to llvmpipe otherwise (`LIBGL_ALWAYS_SOFTWARE=1` forces it).
- Built as an hpkg (`mesa_virgl`) by a CI job cross-compiling Mesa for
  arm64 with the build's own cross tools and the `mesa_devel` sysroot,
  staged in `arm64-patch/packages/` and added to the image like
  `renku_imagetranslators`.

Test: `virgl_probe --gl` (a tiny BGLView-free GL program through the hgl
API, drawing a triangle off screen and reading `glReadPixels`), plus
`glinfo`'s `GL_RENDERER` naming virgl, over ssh in the macOS job.

### Apps and the window

- GLTeapot shown on the Mac's GPU, its frame rate logged; a pixel test in
  `tests/window-e2e.sh` with `RENKU_GPU=virgl`: the teapot's window, from a
  QMP screendump, is not blank and not the llvmpipe picture of the same
  frame (compared by a checksum the test prints, against a llvmpipe run).
- seamless and QMP screendump: the screen is the 2D device's; GL-drawn
  windows reach app_server as bitmaps through the readback above, so nothing
  else changes. Zero-copy presentation (scanning out a host resource) would
  undo that, and is not planned.
- WebKit's accelerated compositing is out of scope until GL apps are solid.

## Status

(The patches were 0113-0115 until main took 0113 for userlandfs; they are
0114 kernel, 0115 mesa_virgl, 0116 GLTeapot now. Run ids below are as they
were.)

- **Milestone 1 done.** QEMU with virgl run 50210250768 built the bundle
  (ANGLE cached) and booted the release ISO with it. GitHub's macos-15
  runner has a Metal device: `-display cocoa,gl=es` (ANGLE) and `gl=core`
  both start there. Build ISO run 50215063506 (virgl-e2e, `virgl_full`) ran
  the whole of `tests/window-e2e.sh` with `RENKU_GPU=virgl` on a new image
  and passed: desktop, damage, drop, clipboard, seamless (pixels, menus,
  drag out, two displays), close = clean shutdown, power button.
- **Milestone 2 done.** 0114 in Build ISO run 50210271066 (boot-smoke,
  desktop-e2e and window-e2e green: nothing changed for 2D); `virgl_probe`
  in the guest on the Mac runner: capsets 1 (v1, 308 bytes) and 2 (v2, 1408
  bytes), a 64x64 render target cleared on the host through ANGLE/Metal
  read back as b=191 g=128 r=64 a=255 (runs 50213562711, 50215063506).
- **Milestone 3 done.** `tools/mesa-virgl/build.sh` cross-compiles Mesa
  22.0.5 (the image's mesa) with HaikuPorts' patchset and
  `tools/mesa-virgl/patches/0001-haiku-virgl.patch` in Build ISO's
  `mesa-virgl` job (cross tools from the build's cache, `haiku_devel` from
  its `haiku-sdk` artifact): the Haiku virgl winsys is vtest's with the
  0114 ioctls for its socket, and the "Virgl" add-on is
  `targets/haiku-softpipe` with virgl's screen (softpipe without a device,
  or the system's "Software Pipe" when there is one). What it took beyond
  the winsys: hgl passing its context to `flush_frontbuffer`, a
  depth/stencil format the host has (`S8_UINT_Z24_UNORM`), virgl's GLES
  tweaks at driconf's defaults, no shader disk cache without build ids.
  Run 50230104358: `glprobe` (a BGLView, a clear and a triangle) got
  `GL_RENDERER` "virgl (ANGLE (Apple, ANGLE Metal Renderer: Apple
  Paravirtual device))", read both colours back exactly and showed them in
  its window. 0115 puts `mesa_virgl` on the image (it had no renderer at
  all). `RENKU_VIRGL_TRACE=1` prints the winsys's every ioctl.
  Build ISO run 50231186282 (new image with 0115, `virgl_full`): every
  OpenGL check passes, the image's own `glprobe` included. What does not
  yet, with the virgl QEMU only: features of the qemu-notch dylib that
  assume QEMU's view's bounds are the guest's pixels -- full screen across
  two displays (0112, merged from mac-ideas4), and in that run a file drop
  and the Dock's minimized mark. The fork's cocoa leaves the bounds at the
  view's points in GL mode and draws the whole surface whatever the bounds
  say; our QEMU patch is to keep them as upstream does and blit only the
  bounds' part.
- **The dylib with the GL view, fixed.** Our QEMU patch keeps the view's
  bounds in the guest's pixels in GL mode, has `glDraw` blit only the
  bounds' part, draws again when they change, and adds the
  `-updateBounds` the dylib replaces (upstream 11.1 has it; the fork, from
  11.0, set the bounds inside `-updateScale`, so the dylib said "no full
  screen across displays here"). The window test's GL section closes its
  windows before the tests that pick windows by their flags.
- **Milestone 4.** 0116 builds GLTeapot into the image's demos (with glu).
  window-e2e starts it with `RENKU_GPU=virgl`, checks its command streams
  go to the host and that its window in a screendump is a shaded picture
  (over a thousand colours and a fifth of its view lit; checked without
  a crash report), not an empty view.

### Frame rates

`glprobe --bench 10`: a lit sphere of 20000 triangles in immediate mode,
spinning, 512x512, swapped every frame (the GL kit's front buffer copy
included), on GitHub's macos-15 runner (Apple's paravirtual GPU):

| run | virgl (ANGLE on Metal) | softpipe (same add-on, `LIBGL_ALWAYS_SOFTWARE=1`) |
|-----|------------------------|------------------------|
| 50236139934 | 11.0 fps | 1.5 fps |
| 50239411013 | 15.4 fps | 1.3 fps |
| 50257822073 | 16.0 fps | 3.2 fps |
| 50262148072 | 11.2 fps | 1.5 fps |
| 50267644423 | 13.4 fps | 1.9 fps |

Five to twelve times softpipe, on a runner's GPU (they share it with other jobs: the same build measures 11 to 16).

On a real Mac the picture is different. With the same ISO (release
2026.12.18.1) and QEMU (run 50241628887), `tests/window-e2e.sh` with
`E2E_VIRGL_ONLY=1` under hvf on an M4 Pro (ANGLE on the M4 Pro's own
Metal) passed every virgl check and measured:

| where | virgl | softpipe |
|-------|-------|----------|
| M4 Pro, hvf (2026-12-18) | 72.5 fps | 81.6 fps |

The runners use TCG, which emulates the guest's CPU. That makes softpipe
slow there, and is most of the five to twelve times. Under hvf the
guest's CPU runs natively, and softpipe keeps up with virgl on this
scene. So virgl on a real Mac is bound by the transport, not the GPU.
What limits virgl here is the transport more than the GPU: every
command waits for its fence (one virtqueue round trip and a host
fence poll each), and the front buffer goes back to the guest each frame
(`TRANSFER_FROM_HOST_3D`, then a copy into the BGLView's bitmap). Batched
submits without a wait, and fences that only block where Mesa waits, are
the next speed-ups. The image's own software renderer would be llvmpipe
("Software Pipe", `mesa_swpipe`), which it does not ship; softpipe is
what draws without virgl.

### Where a frame's time goes

`RENKU_VIRGL_STATS=1` has the winsys print, every two seconds, what each
frame took ioctl by ioctl; window-e2e's benchmark prints it for virgl
unfenced, virgl fenced (`RENKU_VIRGL_FENCED=1`) and softpipe. One frame
of `glprobe --bench`, run 50296457781 (a CI runner, TCG):

| a frame | unfenced | fenced |
|---------|----------|--------|
| submit (1, 9.5 KB) | 3.5 ms | 21.7 ms |
| from host (the front buffer, 1 MB) | 10.4 ms | 8.6 ms |
| copy into the BBitmap | 1.1 ms | 1.4 ms |
| the BBitmap to the view (DrawBitmap) | 17.3 ms | 17.0 ms |
| the rest: glprobe and Mesa | 169.5 ms | 164.8 ms |
| frame rate | 5.4 fps | 3.9 fps |

That runner was slow; another (run 50292570729) measured 21.6 fps
unfenced and 14.3 fenced. What the numbers say:

- One submit a frame, 9.5 KB: Mesa batches the whole frame already. The
  vertices (half a megabyte a frame) never go through an ioctl: they are
  written into resource backings the host reads when it runs the stream.
- Fenced, the submit waited for the host's GPU to finish the frame.
  Unfenced (arm64-patch 0114's `VIRTIO_GPU_3D_SET_UNFENCED`, the winsys's
  default now) it returns once the host has decoded it, and the GPU's
  time moves to the front buffer's readback, which has to wait for it
  anyway. Mesa's own waits (glFinish, glClientWaitSync) send an empty
  fenced stream (`VIRTIO_GPU_3D_WAIT`).
- Under TCG the guest's CPU is most of a frame. Under hvf it is not, and
  what is left is serial: submit, readback, copy, DrawBitmap, one after
  another, with the guest waiting on each.

On a real Mac (M4 Pro, hvf; ISO of run 50288372097, Mesa of run
50296457781, QEMU of run 50241628887, every virgl check passed):

| a frame | unfenced | fenced |
|---------|----------|--------|
| submit (1, 9.5 KB) | 0.257 ms | 10.644 ms |
| from host (1 MB) | 0.804 ms | 0.588 ms |
| copy into the BBitmap | 0.021 ms | 0.023 ms |
| to the view | 0.133 ms | 0.146 ms |
| the rest | 2.586 ms | 1.419 ms |
| a frame | 3.80 ms | 12.82 ms |
| frame rate (glprobe) | 254.0 fps | 78.6 fps |

softpipe: 82.3 fps. Unfenced, virgl is three times softpipe on the
Mac's own GPU; fenced it was a little slower than softpipe, the 72.5 fps
measured before. The fenced submit's 10.6 ms was no GPU time: macOS has
no eventfd, so virglrenderer runs without its sync thread and a fence is
seen done only when QEMU's fence_poll timer polls, every 10 ms.
tools/qemu-virgl/patches/0002 polls every 250 us while anything is
pending, for what still waits on a fence (glFinish, glClientWaitSync,
`RENKU_VIRGL_FENCED=1`). The image's mesa_virgl is 22.0.5-4, with the
unfenced winsys.

With that QEMU (run 50302157619) and the ISO and Mesa of run 50308688438,
on the same M4 Pro:

| a frame | unfenced | fenced |
|---------|----------|--------|
| submit (1, 9.5 KB) | 0.329 ms | 1.768 ms |
| from host (1 MB) | 0.833 ms | 0.609 ms |
| copy into the BBitmap | 0.020 ms | 0.020 ms |
| to the view | 0.221 ms | 0.285 ms |
| the rest | 2.674 ms | 1.504 ms |
| a frame | 4.08 ms | 4.19 ms |
| frame rate (glprobe) | 244.0 fps | 239.5 fps |

softpipe: 73.5 fps. The fenced submit is down from 10.6 ms to 1.8 ms,
and what waits on a fence now runs about as fast as what does not.
GLTeapot from /boot draws on the host's GPU.

## Order, each step green on CI before the next

1. **Host QEMU** -- `qemu-virgl.yml` builds the bundle (ANGLE cached by its
   pin); a second job on a macOS runner unpacks it and boots the latest live
   ISO through the launcher with `RENKU_GPU=virgl`: `virtio-gpu-gl-pci` is
   there next to the 2D device, the guest reaches its desktop (sshd and a screendump
   that is not blank), shuts down cleanly. Then `tests/window-e2e.sh` with it.
2. **Kernel** -- `0114`, `virgl_probe`; build.yml builds the ISO; the macOS job
   runs `virgl_probe` and sees the cleared colour come back.
3. **Mesa** -- the winsys, the add-on, the package; `virgl_probe --gl` and
   `GL_RENDERER`.
4. **Apps** -- GLTeapot pixel test in window-e2e; then games/WebKit as far as
   they go.

## How CI can test it

- GitHub's macOS runners (macos-15, arm64) are VMs: no hvf for a guest of
  their own (TCG, as window-e2e already runs), and a paravirtual GPU. Whether
  that GPU gives ANGLE a usable `MTLDevice` is the first thing the test job
  prints (`system_profiler SPDisplaysDataType`, and QEMU starting with
  `gl=es` at all). If it does not, `gl=core` falls back to OpenGL.framework's
  software renderer, which is still a real GL for virglrenderer to replay on;
  correctness tests can run there even if speed cannot be measured.
- Linux runners (ubuntu-24.04-arm) have Ubuntu's QEMU with
  `virtio-gpu-gl-pci` and virglrenderer; with Xvfb and Mesa's llvmpipe
  (`-display gtk,gl=on` under `xvfb-run`) they can exercise the guest kernel
  and Mesa work independently of the Mac stack -- useful when the macOS job
  is flaky or slow (TCG on a macOS runner is slower than on Linux arm64).

## Risks

- **ANGLE's build** on a runner: gclient sync and a Metal-only build is
  large (GBs, ~1 h). Cached by pin; vulkan/gl/null backends and tests off.
- **No Metal on the runner**: see above (`gl=core`).
- **TCG speed**: a 3D guest under TCG on CI is slow; tests stay small.
- **The fork moves or disappears**: everything is pinned by SHA and the
  bundle records its sources; if a pin vanishes (as two of the `v` repo's
  already have) the next-newest reachable one is taken and recorded.
- **Mesa version skew**: the winsys targets the Mesa the image ships; a
  newer Mesa from RenkuPorts means re-basing a small directory.
- **Notch dylib in GL mode**: it hooks cocoa by class and selector names;
  the fork keeps `QemuCocoaView`, `updateUIInfoLocked`, `handleEvent:`,
  `QemuCocoaAppController`; `pixman_image` is restored by our patch. Each
  feature the window test covers is checked with the virgl QEMU.
- **Security**: virglrenderer replays guest command streams on the host's
  GPU stack -- a larger attack surface than 2D. It was opt-in until it
  became the default on Macs (`--gpu 2d` still turns it off).

## Licenses

QEMU GPL-2.0 (the bundle says where its exact source is); virglrenderer
MIT; libepoxy MIT; ANGLE BSD-3-Clause; Mesa MIT; Haiku's driver MIT (Jérôme
Duval). Odaki's macOS work is credited in `tools/qemu-virgl/build.sh` and
the bundle's `SOURCES`.
