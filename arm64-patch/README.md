# arm64 media stack patch for Haiku

Gives an arm64 Haiku built with the `@minimum-mmc` profile a working audio
path: `/dev/audio`, `media_server`, and the add-ons a recording or playback
application needs.

[한국어](README.ko.md)

## The problem

The `minimum` image definition does not merely leave media applications out,
it removes the media stack itself:

```
SYSTEM_ADD_ONS_DRIVERS_AUDIO = ;
SYSTEM_ADD_ONS_MEDIA = ;
```

and `media_server` is absent from `SYSTEM_SERVERS`. An image built from it
boots with no `/dev/audio` at all, and the serial log says

```
Launching x-vnd.haiku-media_server failed: No such file or directory
```

Any application that opens the Media Kit reports that there is no audio
device. This is not a driver problem and nothing installed afterwards fixes
it: `media_server` is part of the `haiku` package, so which profile the image
was built from decides whether it exists.

`@nightly-mmc` would include the media stack, but it does not build on arm64:

- `libmidi.so` is only built when the `fluidlite` build feature is on, and
  there is no `fluidlite` package for arm64. The image definition asks for
  the library unconditionally, so jam stops with `don't know how to make
  libmidi.so`.
- The WonderBrush translator's Jamfile never adds its own `support/`
  directory to the header search path, so `bitmap_compression.h` and
  `blending.h` are not found.

## What the patches change

`patches/0001-minimum-media-stack.patch` adds to the `minimum` definition:

| Added | Why |
| --- | --- |
| `media_server`, `media_addon_server` | the servers themselves were missing |
| `libmedia.so` | the servers and applications link against it |
| `libgame.so` | `media_addon_server` needs it, and fails to load without it |
| `hda`, `usb_audio` | the audio driver list was empty |
| `hmulti_audio.media_addon`, `mixer.media_addon` | the media add-on list was empty |

`patches/0002-wonderbrush-support-headers.patch` fixes the header search path
in the WonderBrush translator. It is not needed for `@minimum-mmc`; it is here
because it is a real bug anyone building `@nightly-mmc` will hit.

`patches/0003-efi-cd-boot.patch` makes `@minimum-cd` build on an EFI target.
It is a build fix only: the ISO it produces starts the boot loader but cannot
be booted to a desktop, for the reason given under
[Installable media on arm64](#installable-media-on-arm64).

`@minimum-anyboot` builds for arm64 in RenkuOS/Source itself since
`f66fd2a53d` ("build: EFI-only anyboot and CD images"); this set's former
`0004-arm64-anyboot` is retired.


### Beyond audio: 0005-0137

What testing every application on an installed arm64 system turned up, fixed
in the image rather than worked around in it:

| Patch | What was wrong |
| --- | --- |
| *(0005 retired)* | `0005-arm64-pl031-rtc` read the PL031 so the clock did not start at 1970. RenkuOS/Source `43d7d0bbf5` ("arm64: read the real-time clock from EFI at boot") solves the same problem through EFI `GetTime()`, so the patch is gone. |
| `0006-arm64-rchromium-fixes` | R Chromium's arm64 package requires `haiku_rchromium_fixes`; the arm64 `haiku` package now provides it. Of the fixes it stands for, upstream has the vm unwire (`8419e7c83d`) and TLS descriptor relocations (`ff2012cefa`) itself; what remains here is the runtime_loader no longer taking a modern arm64 image without a `.comment` section for gcc 2 and looking for its libraries in an `x86_gcc2` subdirectory. |
| `0007-app-server-layer-text` | From haiku-rwebpositive-arm64: text bounds in app_server layers. It used to also fix the page table query in VMSAv8TranslationMap::Query; RenkuOS/Source has had that since b71ca76473, so that half was dropped. |
| `0008-minimum-image-certs-and-repos` | No root certificates; a HaikuPorts config for a repository that does not exist on arm64; and Haiku's own repository, whose newer `haiku` package would replace this patched one on `pkgman update`. Now: certificates, and the RENKU Apps repository preconfigured instead. |
| *(0009 retired)* | `0009-arm64-zstd-feature` declared zstd packages so packagefs could read zstd packages. RenkuOS/Source's own arm64 repository (`renkuos.freemyip.com/repo/renkuosports/arm64`, since `a21a8b1a59`) lists `zstd`, `zstd_devel` and the source package itself. |
| *(0010 retired)* | `0010-media-recorder-start-producer`: upstream `fe463c423e` is the same fix. |
| `0011-app-server-cjk-fallbacks` | Korean/Japanese/Chinese drew as boxes unless a font named "Noto Sans CJK JP" was installed, which on arm64 it cannot be. |
| `0012-minimum-cli-tools` | A fresh guest could fetch nothing but through pkgman: no curl, wget, tar, gzip, grep or sed. Adds them to the image; all come from RenkuOS's own arm64 repository. |
| *(0013 retired)* | `0013-kernel-sock-nonblock`: merged upstream as [RenkuOS/Source#1670](https://github.com/RenkuOS/Source/pull/1670) (`54321b5f99`). |
| `0014-minimum-webpositive` | WebPositive was not in the minimum image. RenkuOS/Source builds it for arm64 since `78e50dd3c4`, against HaikuWebKit from its RenkuPorts repository, but only puts it in the release and nightly profiles; this adds it (and `sqlite`, `dav1d`, `libavif1.0`, `noto_sans_cjk_kr`) to the minimum profile on arm64. It used to ship a prebuilt `webpositive` and `haikuwebkit` from `packages/`. |
| `0015-arm64-webpositive-icu-data` | WebPositive crashed opening any page needing real text layout (google.com, reliably): `WTF::TextBreakIteratorICU`'s constructor calls `RELEASE_ASSERT` when ICU's `ubrk_open()` fails, and it failed even for the empty/root locale. Cause: arm64's bootstrap-profile `icu74` package ships a `libicudata.so.74` that is a ~130 KiB stub, not the ~30 MiB dataset WebKit needs for break iteration -- that full dataset sits unused right next to it as a loose `data/icu/74.1/icudt74l.dat`. Fix: `data/system/boot/SetupEnvironment` now exports `ICU_DATA` at that path on arm64, which is ICU's own documented override for exactly this. |
| `0016-arm64-openssh` | No `sshd` running. Adds the repository's `openssh` to the image and starts it at boot via `data/launch/sshd`, after `data/system/boot/SshdKeygen` makes sure the settings and host keys exist (the package has no launch script of its own). The service launches through `/bin/sh -c "sshd -D"` rather than a direct `launch` -- settled by hitting the failure: direct launch leaves sshd listening yet refusing every connection. Before the exec, `SshdKeygen` also waits (at most 600 s) for sshd's privilege separation user, which package_daemon adds only late in first boot processing: without it sshd exits at once ("Privilege separation user sshd does not exist") and launch_daemon relaunches it once a second until the user is there; if it never comes, `SshdKeygen` adds it as package_daemon would. |
| *(0017 retired)* | `0017-tcp-timer-teardown`: upstream has the identical change. |
| *(0018 retired)* | `0018-tcp-spawn-unbound` fixed a `_Spawn()` panic (`bound endpoint ... not in hash!`) the same way upstream's own `96d06c2e46` ("tcp: _Spawn() resets local address", cherry-picked from mainline Haiku) now does -- identical one-line fix, same file, same spot. Removed outright rather than kept empty like 0005/0007: nothing of it is this project's own anymore. The gap in the numbering is deliberate, not a renumber of everything after it. |
| *(0019 retired)* | `0019-net-notifications-keep-loaded`: upstream has the identical change. |
| `0020-minimum-rappmarket` | R AppMarket had to be `pkgman install`ed by hand. Ships `packages/rappmarket-1.2.6-2-arm64.hpkg`, declared in the arm64 repository list and `AddHaikuImageSystemPackages`. |
| *(0021 retired)* | `0021-arm64-libroot-swap-float`: upstream `60be83bacc` is the same fix. |
| `0022-minimum-image-translators` | The minimum profile ships STXTTranslator alone, so ShowImage opened nothing and a JPEG set in Backgrounds was never drawn. Adds `packages/renku_imagetranslators-1.0.0-1-arm64.hpkg` (AVIF, BMP, GIF, HVIF, ICO, JPEG, PCX, PNG, PPM, PSD, RAW, RTF, SGI, TGA, WebP, WonderBrush), prebuilt because arm64 HaikuPorts has no libjpeg/libpng/libwebp/libavif -devel packages; they link the copies haikuwebkit and libavif1.0 already put on the image. How it was built: `imagetranslators/`. |
| *(0023 retired)* | `0023-arm64-kernel-empty-translation-map`: upstream has the identical change. |
| *(0024 retired)* | `0024-libbe-app-launched-by-exec`: merged upstream as [RenkuOS/Source#1672](https://github.com/RenkuOS/Source/pull/1672) (`9346cfa999`). |
| *(0025 retired)* | `0025-usb-disk-recover-after-timeout`: upstream has the identical change. |
| *(0026 retired)* | `0026-vm-free-shadowed-modified-pages`: merged upstream as [RenkuOS/Source#343](https://github.com/RenkuOS/Source/pull/343). |
| `0027-vfs-unlock-io-context-before-free` | `vfs_new_io_context()` freed the new context with its lock still held when the FD table could not be allocated (`acquire_spinlock(): Failed to acquire spinlock ... (value: deadbeef)` from `fork()` in R Chromium, under memory pressure). Upstream now unlocks first; this also destroys the lock before the context is freed. |
| *(0031 retired)* | `0031-arm64-fix-icache-line-size-shift`: upstream rewrote `arch_cpu_sync_icache()` (CTR_EL0 read once, IDC/DIC honoured) and no longer computes an icache line size at all. |
| *(0032 retired)* | `0032-launchdaemon-restart-throttle`: upstream has the identical change, including the deferred relaunch through a thread posting to the launch_daemon's own port rather than `BMessageRunner`. |
| `0033-media-server-addon-launch-retry` | `media_server` gave up and `exit(1)`ed after one failed attempt (signature lookup, then a path-based fallback) to launch `media_addon_server`. Confirmed via `launch_daemon`'s exit-status logging: status 1 in a boot that never reaches a desktop (NIC attached), status 0 in one that does. Now retries the whole signature-then-path sequence up to 20 times, 100ms apart, before giving up -- a real, well-contained robustness fix on its own, though confirmed NOT sufficient by itself to fix the underlying issue (see below). |
| `0034-autologin-startsession-retry` | `autologin` is a one-shot `job` (not a `service`), so a single failed `getpwuid(0)` or `BLaunchRoster().StartSession()` call means no user session, hence no desktop, ever -- with nothing else about the boot visibly wrong. Confirmed via the same exit-status logging, and traced one step further: `getpwuid(0)` returns `NULL` on every one of 30 retries over 3 seconds when this happens, persistent rather than transient. Now retries both calls together for a few seconds before giving up -- same reasoning as `0033`, and likewise confirmed not sufficient alone: the real bug, found and fixed below, is why `getpwuid(0)` kept failing in the first place. |
| *(0036 retired)* | `0036-packagefs-stat-detached-node` (air/OS 8d1ca6e9b5 by jmgasper): merged upstream as [RenkuOS/Source#1675](https://github.com/RenkuOS/Source/pull/1675) (`e1f33fb299`). |

| `0037-app-server-dpi-ui-scale` | With no font sizes chosen, app_server picked the UI scale from resolution alone (x1.5 above 1920x1080, x2 above 3840x2160) -- a 13" 2560x1664 laptop panel and a 27" 2560x1440 monitor got the same scale despite wildly different pixel density. Now reads the panel's physical size from EDID and uses `dpi / 110`, in quarter steps between 1 and 3; no EDID keeps the old resolution rule. The scale goes to upstream's own UI scale (`471796f0ea`, #1235: the fonts at their 100% sizes times the scale, as Appearance sets it). Ported from [renkuos-apps/renku-retina](../../renkuos-apps/renku-retina) (its own patch 0001, normally shipped as the `rretina` package for a later `pkgman install`) -- folded into the image itself so the correct scale is already picked during the very first live boot, before Installer ever opens, not only after a later package install. Confirmed on the real target Mac: EDID read as 29x18 cm at 2560x1664 (≈224 dpi) picks 2x, the right scale for that panel. |
| `0038-tracker-desktop-location-scale` | Desktop icon locations are saved in pixels, so when the UI scale changes (a larger default font on a HiDPI display, or a user-chosen font size) the icons and their labels pile on top of each other. Tracker now records the scale positions were saved under (`_trk/pinfo_scale` on the desktop directory) and scales them to the current one when loading; a save under a new scale rewrites every icon's location (and drops the ones kept for other screen frames), so the icons nobody moved do not keep the old scale's pixels. Ported from renku-retina (patch 0002); see `0037` for why it is baked into the image. |
| `0039-ui-scale-setting` | Adds a "UI scale" menu (Automatic, 100%, 150%, 200%) to the Screen preferences, which sets upstream's UI scale (`set_ui_scale()`, the one Appearance sets) -- and, unlike Appearance, can leave it automatic: "Automatic" leaves `auto` in `~/config/settings/system/app_server/ui_scale` so `0037`'s EDID-based decision runs on every boot instead of a saved scale overriding it. Its "restart the desktop?" alert does not hold the Screen window's thread, and the window fits itself to its layout after a scale change. Ported from renku-retina (patch 0003); see `0037` for why it is baked into the image. |
| `0040-virtio-gpu-follow-host-size` | Upstream now shares the device between opens and refuses modes larger than the frame buffer, but still allocates a fixed 3840x2160 one. This allocates the largest it can get contiguous memory for -- 7680x4320 (8K), then 5120x2880 (5K), then 3840x2160 (4K) -- because `run-qemu-renku-arm64.sh` offers the guest the host's own resolution, which can exceed 5K (6720x2836 from `system_profiler` on an Apple Silicon Mac Mini). Also adds `VIRTIO_GPU_GET_PREFERRED_SIZE` (asks QEMU for its current window size, re-reading the EDID with it) and fixes a command-completion wait that could block forever on a completion it had already missed (an intermittently black screen). Ported from renku-retina (patch 0004). |
| `0041-arm64-auto-install-rchromium` | A fresh install had no browser until someone opened R AppMarket or ran `pkgman` by hand. Adds a `renku-install-rchromium` job to `data/launch/user`'s `desktop` target: gated on `not read_only` (same condition `create-installer-link` already uses to tell a real install apart from the live/install medium, whose write area is far too small for a browser package -- the exact "No space left on device" pkgman gives there), triggered `on network_available` (same condition `update-time` already uses), and gated on a marker the job's own script (`data/system/boot/renku-install-rchromium`) writes only once `pkgman install -y rchromium` actually succeeds, so a boot with no network yet or an unreachable server just retries on the next boot. Deliberately not built on the stock `first-login`/`PostInstallScript` mechanism, since that marker is deleted unconditionally whether the script succeeds or not, giving it exactly one try, ever. |
| `0042-live-image-rchromium` | The USB install medium (above) still needs a real boot with network to get R Chromium. The live medium -- what [MacRenkuOS](https://github.com/rainygirl/MacRenkuOS) actually boots -- ships it already on the image instead, the same `build-renku-arm64-iso.sh` tree built a second way: `RENKU_LIVE_BUILD=1` adds `rchromium-154.0.8036.0-36` to `AddHaikuImageSystemPackages`, gated in `DefaultBuildProfiles` behind that jam variable so the plain install build never requests it. Needed re-vendoring first: `package_repo` refuses a package whose vendor differs from the rest of this local HaikuPorts-info repository, the exact constraint `0012`'s curl/wget and `0020`'s rappmarket already hit, worked around there by rebuilding each from its own recipe with the vendor forced to "Haiku Project" -- not practical for a multi-hour native Chromium build. `build-renku-arm64-iso.sh` instead re-vendors the already-built hpkg: builds the host `package` tool (`<build>package`, the same way jam builds any other host-side build tool), extracts the downloaded hpkg, edits the vendor line in the `.PackageInfo` extraction writes out, and repacks with that edited copy -- same binaries, only the metadata differs. |
| `0043-live-image-no-installer` | The live medium (`RENKU_LIVE_BUILD=1`) is meant to be run straight off the medium -- there is no install to make there. Filters `Installer` out of both `SYSTEM_APPS` and `DESKBAR_APPLICATIONS` under that same jam variable. `data/launch/user`'s own `create-installer-link` job (the one that puts an Installer shortcut on the Desktop on a read-only/live boot) already gates on `file_exists /boot/system/apps/Installer`, so dropping the binary is enough on its own to stop that shortcut from appearing too -- no change needed there. |
| `0044-live-image-skip-firstboot` | `0043` left FirstBootPrompt's Install/Try it out screen itself still showing on every live boot (the medium is always read-only, which is what `data/launch/user`'s `run` job uses to decide whether to show it), with "Install" now a dead button since the binary is gone (`FirstBootPromptWindow` draws it unconditionally, with no check that Installer still exists). `run`'s own condition only ever enters `first_boot` when `/system/bin/FirstBootPrompt` exists, so filtering it out of `SYSTEM_BIN` under `RENKU_LIVE_BUILD=1` -- same mechanism as `0043` -- is enough on its own to boot the live medium straight to the desktop, no `data/launch/user` change needed. |
| `0045-boot-splash-logo` | Before `app_server` ever starts, QEMU's own window has nothing to show -- EDK2/the EFI boot loader haven't painted anything over virtio-gpu yet, so the cocoa display's own "Display output is not active" placeholder is visible for however long that takes. RenkuOS/Source's own boot loader already draws a logo into that exact gap (`video_display_splash()`, already wired up in `default` builds) -- it was just compiled with an empty 372x96 image, since the non-trademark build removes Haiku's own logo and never substituted one of RenkuOS's own. Ported as-is from [`renkuos-logopatch`](../renkuos-logopatch/) (generated against this same pinned commit): swaps in a high-contrast RenkuOS wordmark in `headers/private/kernel/boot/images.h`, nothing else. Not an arm64 fix -- it's blank on every architecture upstream builds this way -- but worth carrying here since it is otherwise the only moment of this image's boot that shows no RenkuOS branding at all. |
| `0046-live-disk-grow-boot-volume` | The live medium's `/boot` is the image's own 300 MiB BFS partition, so it stayed 300 MiB (about 10 MiB free) however large the disk around it was -- small enough that R Chromium's shared memory, which lives in `/tmp` on that volume, ran out for one large frame. Shipping a bigger image would put that size on every download; instead `run-qemu-renku-arm64.sh --live` gives the qcow2 overlay a 16 GiB virtual size (free until written), and the guest grows into it. On first login, a `renku-grow-boot` job in `data/launch/user` runs `renku_grow_boot --restart` (new, `src/bin`): on the live disk layout only (ISO 9660 hybrid; MBR with BFS, then the ESP right after it, nothing else) it copies the ESP to the end of the disk, verifies the copy, stretches the BFS partition up to it, writes `grow_to_partition true` to `~/config/settings/kernel/drivers/bfs`, shows a notice and restarts. On that restart BFS's `Volume::Mount()` grows the file system before the journal, cache and allocator start (`_GrowToPartition`); BFS cannot otherwise be resized (`ResizeVisitor` is a stub). BFS treats everything up to the end of the log as reserved, so the log keeps its end and the larger bitmap takes its first blocks (2048 -> 1546 blocks for 16 GiB); nothing else moves. Needs a clean log; anything unexpected leaves the volume alone. Verified from a fresh 16 GiB overlay: notice on first login, `bfs: grew "Haiku" from 153600 to 8385024 blocks`, `/boot` 16.0 GiB, `checkfs` clean. Found on the way: files added to `system boot` at the end of the minimum image definition never reach this image, which is why 0041's `renku-install-rchromium` script is missing from it too. |
| `0047-webdav-share-boot-volume` | QEMU's cocoa display has no shared-folder channel and Haiku has no virtio-9p/virtiofs driver, so files only moved between the Mac and the guest over SSH or the network. Adds `renku_webdavd`, a small WebDAV server started by a `data/launch/system` service, serving `/boot/home` on port 2280 to the QEMU host only (10.0.2.2, plus 127.0.0.1 -- not the LAN `--bridged` adds), and only to requests addressed to `127.0.0.1`/`localhost`, so a web page rebinding its own name to 127.0.0.1 (DNS rebinding) is refused too. The share sits at `/<share key>/RenkuOS/`: the launcher makes a share key and a control key every run and hands them over a QEMU guestfwd (the guest connects to 10.0.2.100:2281, which only it can reach), since the peer check cannot tell the launcher from any other process on the Mac -- a key in the path, not a password, because `mount_webdav` takes passwords only from the keychain or a dialog, and `webdavfs_agent` then asks for keychain access in a dialog of its own. With no keys offered (an older launcher) it serves `/RenkuOS/` as before. Paths are confined to the root with symbolic links resolved. `POST /.renku/shutdown` with the control key runs `/bin/shutdown`: the launcher's clean shutdown on a window close or Ctrl-C, since the guest ignores QEMU's ACPI power button. `run-qemu-renku-arm64.sh` forwards it to `127.0.0.1:2280` and mounts it with `mount_webdav -S`, so it appears in Finder as a read-write network volume with no login dialog. Implements what macOS's webdavfs needs to mount read-write (DAV class 2: LOCK/UNLOCK granted, not enforced; chunked PUT); keeps the `._*` AppleDouble files and `.DS_Store` macOS writes next to everything in memory instead of in the guest's folders; stores Hangul names macOS sends decomposed (NFD) composed (NFC), as Haiku expects. `POST /.renku/time?s=<seconds>` with the same key sets the guest's clock, which stands still while the Mac sleeps; the launcher sends the Mac's time after a sleep or a QMP stop. |
| `0048-home-volume` | The live medium's writes land in a qcow2 overlay of the ISO, and an overlay belongs to one ISO: `qemu-renkuos.sh` deletes it for a new release, and the home folder went with it. `run-qemu-renku-arm64.sh --live` now also attaches a disk of its own (`renku-arm64-live-home.qcow2`, as a modern-only virtio-blk disk: a second USB disk with a file system hangs the boot, and see `0051` for legacy ones). In `vfs_mount_boot_file_system()`, after `/boot` and before the home packagefs on `/boot/home/config`, the kernel mounts a whole-disk BFS volume named "RenkuOS Home" on `/boot/home`; a writable disk with no file system that starts with `RENKUOS-HOME-BLANK` (what the launcher writes into a disk it has just made) is initialized as that volume first, and nothing else ever is. Whatever the image's home folder has and the volume does not is copied over, attributes included -- all of it into a new volume, and what a newer image adds (told apart by the boot volume root's creation time, kept in `config/settings/renku_home_image`). In the kernel because nothing in user space runs before the home packagefs is mounted inside `/boot/home`. Any failure leaves `/boot/home` on the boot volume. |
| `0049-acpi-ged-power-button` | QMP `system_powerdown` did nothing: QEMU's arm64 `virt` is a hardware-reduced ACPI machine, where the power button is a Generic Event Device (`ACPI0013`) whose interrupt makes the OS run `_EVT`, which notifies the button device (`PNP0C0C`). Nothing handled a GED, and `acpi_button` (what `power_daemon` listens to) was x86-only. `acpi_button` is now in the arm64 image and, while its power button is open, handles the GED too: the interrupts from `_CRS`, `_EVT` run from a thread. Also adds `arch_int_configure_io_interrupt()` for the GICv3 and the GICv2, which made every SPI level-triggered -- QEMU's GED pulses its line, and a pulse could come and go unseen (QEMU gives hvf a GICv3 and TCG a GICv2: with only the GICv3 done, the button worked on a Mac and not in CI). |
| `0050-follow-window-size` | `0040` reports the size QEMU proposes (its window's), but what acts on it, R Retina's `rretina_resize`, was only in R Retina's package. `renku_resize` (that tool, MIT, by the same author) is in the image now and starts with the desktop: it switches the screen to the proposed size once it has held still for a second, quits without virtio-gpu, and steps aside when R Retina is installed. Headless and macOS full screen propose the boot size, so nothing changes there. |
| `0051-pci-io-bar-port-address` | A `virtio-blk-pci` disk made QEMU log `virtio-blk missing headers` and stop the device a few seconds into the boot. `PCI::_GetBarInfo()` ran every BAR through `pci_ram_address()`, which looks only among memory ranges, so on arm64 every I/O BAR came out as port 0 -- and `virtio_pci`'s legacy mode drives a device through its port. virtio-net, normally the only legacy device, sat at port 0 by luck; with a disk added the firmware put the disk there, and `virtio_net` drove the disk (reset it, set up two queues, queued receive buffers). I/O BARs now keep their port number, which `pci_read_io_*()`/`pci_write_io_*()` map through the I/O port range themselves, as on x86. That made `get_io_port_address()` reachable with real ports, so it now counts from the start of the I/O range (`range.pci_address`) instead of port 0 and returns NULL when the range could not be mapped; QEMU's `virt` puts the window at port 0, so nothing changes there. Upstream code; worth upstreaming. |
| `0052-reinstall-apps` | The live session's system, `/boot/system/packages` included, is in the overlay, which a new release (or a reset) starts over: everything installed with pkgman or R AppMarket was gone, while the home folder stayed (`0048`). `renku_apps` (new, `src/bin`, a `data/launch/user` job) records the packages at the first login of a fresh system (told apart by a marker in `/boot/system/settings`, which goes with the overlay) as the image's own, keeps the names of those installed beyond them in `~/config/settings/renku/apps`, and at the first login of the next fresh system installs them again with pkgman (all at once, else one by one; retried for ten minutes while nothing installs), with a notification. What cannot be installed stays on the list for the next login. When `/boot/home` is on the boot volume nothing is put back. It also tells about updates to those apps: a few minutes after login and then once a day it runs `pkgman refresh`, compares the installed versions with the repositories' with the package kit, and names the newer ones in a notification that runs `pkgman update` for them in a Terminal when clicked (not twice for the same versions). |
| `0053-image-harfbuzz` | `libfreetype` loads `libharfbuzz.so.0` with dlopen (FreeType's dynamic HarfBuzz) rather than linking it, so the freetype package does not require harfbuzz and the minimum image went without: every program that loaded fonts, app_server first, logged `Cannot open file libharfbuzz.so.0 (needed by libfreetype)` (109 times one boot), and the autohinter had no shaping for complex scripts such as Hangul. harfbuzz and graphite2 (its one requirement the image lacked) are on the image now; app_server loads both. |
| `0054-virtio-block-discard` | The home disk (`0048`) is attached with `discard=unmap`, but `virtio_block` took no discards (BFS and `fstrim` support `B_TRIM_DEVICE`; the driver answered `B_DEV_INVALID_IOCTL`), so the disk file only grew. The driver now negotiates `VIRTIO_BLK_F_DISCARD` and serves `B_TRIM_DEVICE` with `VIRTIO_BLK_T_DISCARD` requests (one range each, as QEMU takes; rounded to the discard alignment, split at `max_discard_sectors`); `do_io()` waits for the device lock instead of returning `B_BUSY`, which the I/O scheduler never retries. A `data/launch/system` job runs `fstrim /boot/home` once a boot. |
| `0055-korean-input-method` | Hangul showed but could not be typed. `koreanime` (RENKU Apps' Korean input method: 2-beolsik/3-beolsik, a Deskbar indicator, hanja) is on the image, staged from `arm64-patch/packages` with its vendor changed to "Haiku Project" (only `.PackageInfo` differs). From 1.1.1 it selects itself only while the first preferred language is Korean and follows a change of language (Locale preferences): Korean selects it at once, another language goes back to the keymap. `system/settings/koreanime/keep_locale` keeps its post-install script, which switches the system to Korean when installed by hand, from changing the language. |
| *(0056 retired)* | `0056-deskbar-stop-icon-preloader`: merged upstream as [RenkuOS/Source#1673](https://github.com/RenkuOS/Source/pull/1673) (`19242f3f56`). |
| `0057-print-to-mac` | The image had no printing at all (`@minimum` leaves out `print_server`, Printers and every driver and transport). They are back with IPP and Print To File, and with a driver of this port's own, `PDF` (MIT): recent macOS takes PostScript only for a PostScript printer, while its CUPS takes PDF for every printer; the one existing Haiku PDF driver, HaikuArchives' PDFWriter, is built on PDFlib Lite 5.0.3, whose licence makes the whole OS the "integrated product" and requires a commercial licence outside a few exemptions. The pages are not rendered: the job's BPictures are played back and each drawing operation becomes the same one in PDF -- paths, images with their transparency as soft masks, text as glyph outlines (from the font app_server would fall back to for a character the font lacks) under an invisible text layer, so the PDF is sharp at any size and its text, Hangul included, can be searched and copied. `ServerFont::GetGlyphShapes()` made each quadratic TrueType segment a cubic with the wrong control points (an "O" came out octagonal); fixed. `data/system/boot/renku-mac-printers` (once a boot, a boot script in the haiku package) sets up the Mac's printers from the list the launcher offers at 10.0.2.100:2282, printing to its CUPS at 10.0.2.100:631 (see "Printing" in `run-qemu-renku-arm64.sh`). |
| `0058-notifications-to-mac` | `notification_server` also writes each notification it shows (not progress ones) to `~/config/cache/renku-mac-notifications`, when that folder exists; the launcher makes it over the share, takes each file and shows it in the Mac's Notification Center (see "Mac notifications" in `run-qemu-renku-arm64.sh`). |
| `0059-rchromium-script-in-package` | `0041`'s R Chromium install never ran: `AddFilesToHaikuImage system boot` puts the script under the volume's `/boot/system/boot`, which packagefs hides (only packages, settings, cache, var and non-packaged show through). It is in the haiku package now, with the other boot scripts. |
| `0060-host-trackpad-scrolling` | QEMU's Cocoa window makes a notch of each scroll event, so a trackpad scrolls in jumps. `renku_scroll`, an input_server device, takes "dx dy" lines in fractions of a notch on port 2283 (from the host only) and sends them as `B_MOUSE_WHEEL_CHANGED`; the launcher's dylib sends a precise scroll's deltas there instead of to QEMU. |
| `0061-virtio-balloon-free-page-reporting` | QEMU keeps every page the guest ever touched. The virtio balloon driver was never attached (named as a `drivers/misc` module inside the virtio bus manager) and had an uninitialized flag and a reservation never released; it is a module of its own now, follows the host's target, and reports free memory in 2 MiB runs (free page reporting), which QEMU discards. On macOS that discard frees nothing, and under hvf memory the guest touched stays QEMU's while it is mapped into the VM: the launcher's dylib takes the range out of the VM's map, puts a fresh anonymous mapping over it and maps it back (2.5 GB used and freed in the guest: QEMU's footprint 3.4 GB, then 1.6 GB) |
| `0062-drop-into-folder-window` | Files dragged from the Mac onto QEMU's window went to the Desktop wherever they were dropped. `renku_drop` (a background app started at login) watches `~/config/cache/renku-drops`, where the launcher's dylib uploads what was dropped through `renku_webdavd` and then a request: where on the screen it was dropped. The window in front there (app_server's own window order) is looked up in Tracker by its frame, and the files are moved into the folder it shows -- the Desktop when it is no folder window. |
| `0063-virtio-gpu-damage-updates` | `virtio_gpu`'s update thread sent the whole screen to the host 50 times a second whether anything changed or not (at 2560x1664, 850 MB a second for an idle desktop). Upstream now has app_server report what it changes to the accelerant (`f21704cbdb`) and `virtio_gpu` skip the copy while nothing did (`5cff35aed9`), but copy the whole screen when anything did. On top of that, the accelerant keeps the bounds of what changed in the shared info and only that rectangle is sent; the whole screen while a `BDirectWindow` or `BWindowScreen` draws to the screen itself. |
| `0064-mac-folder-volume` | A folder of the Mac as the volume `/Mac`. Haiku has no virtio-9p or virtiofs driver, and its NFS clients would need an NFS server on the Mac, which macOS runs only as root; `renku_macfs`, a userlandfs FUSE add-on, speaks a small line protocol to 10.0.2.100:2284 instead, where the launcher's guestfwd starts `tools/mac-folder.pl`, confined to the folder, for each connection. `userland_fs` is added to the minimum arm64 image and repository; `renku-mac-folder`, a login job, mounts it. |
| `0065-renku-clipboard` | RenkuOS's clipboard and the Mac's are one. QEMU's cocoa display has no clipboard support and Haiku no virtio-console, so `renku_clipboard`, a background app started at login, listens on port 2285 (peers 10.0.2.2 and 127.0.0.1 only), where the launcher forwards a port of the Mac's 127.0.0.1 and the qemu-notch dylib is the other end. Text, styled text (BTextView's text_run_array to and from RTF, through the RTF translator's own parser) and pictures (PNG, with an archived BBitmap as ShowImage puts them) go both ways; a change here is sent as it happens (B_CLIPBOARD_CHANGED). `--copy`/`--paste` are pbcopy/pbpaste. |
| `0066-mac-folder-follows-mac` | What changes in the Mac's folder reaches Tracker at once. libuserlandfs_fuse gains `fuse_haiku_notify_entry()`, a Haiku extension through which a FUSE file system tells the node monitor of an entry created, removed or changed behind its back (`FUSEVolume::NotifyEntryChanged()`); `renku_macfs` hears of them on a connection of its own (`EVENTS`/`WATCH`, `tools/mac-folder.pl` looking at the folders it listed once a second). Also up to four request connections, a 60 s limit on an answer, and 1 MB read ahead for small reads. |
| `0067-seamless-window-shapes` | Where RenkuOS's windows are, for seamless mode on the Mac (`--seamless`): app_server answers `AS_GET_WINDOW_SHAPE` (`'RSws'`) with a window's frame, its decorator's footprint (tab and border) and whether it is shown, focused or the desktop's (`Desktop::WriteWindowShape()`, libbe's `BPrivate::get_window_shape()`); `renku_windows`, started at login, tells up to four connections on port 2286 (peers 10.0.2.2 and 127.0.0.1) the current workspace's windows, front to back, whenever they change. The qemu-notch dylib cuts each out of QEMU's picture of the screen as a Mac window of its own, RenkuOS's tab and border included, and sends clicks and keys back through QMP. Each window's line also names its application (signature, name) and title, minimized windows are listed too, and the Mac may ask for an application's icon (a 128x128 PNG) and bring a window to the front: titles on the Mac windows, the front application's icon as QEMU's Dock icon, RenkuOS's applications and windows in its Dock menu. |
| `0068-ui-scale-follows-density` | The UI scale follows the display's pixel density. app_server picks the scale from the EDID once, at start (`0037`); `renku_resize` (`0050`) works it out again after each switch to the size QEMU proposes, and where it changed and the scale is Automatic (`ui_scale` "auto", or none chosen), sets upstream's UI scale to it (`set_ui_scale()`) and restarts Tracker and Deskbar. A window moved to another monitor, or full screen on another one (the qemu-notch dylib then proposes that display's native resolution), changes the density; resizing a window does not. |
| `0069-trackpad-gestures` | The Mac trackpad's pinch, smart zoom and swipe: `renku_scroll` (`0060`) takes `zoom in`/`zoom out`/`zoom reset` (Command and + - 0, sent to the window in front as the keyboard would) and `workspace +1`/`-1` (`activate_workspace()`, none past the first or the last); the qemu-notch dylib sends them for the gestures QEMU's view ignores. |
| `0070-virtio-sound` | An audio driver for QEMU's virtio-sound, where only a stub was: a device-manager multi_audio driver (`/dev/audio/hmulti/virtio_sound/1`) with the control, event, tx and rx queues and the PCM commands of VIRTIO 1.2 5.14; output and input, 2 channels at 44.1/48 kHz, 16-bit or float, 3 slots of 960 frames (`~/config/settings/kernel/drivers/virtio_sound` changes them). Against HDA, measured into a wav: 101.7 ms latency (257.7), no clicks under load (15), less of QEMU's CPU. The launcher attaches it with `RENKU_AUDIO_DEVICE=virtio`; HDA stays the default. |
| `0071-pkgman-packages-as-published` | The packages of this port that RENKU Apps (pkgman.rainygirl.com/arm64) publishes at the pinned version go on the image as the very files it publishes: `AddPackageFilesToHaikuImage` on what `RENKU_PKGMAN_DIR` holds, where `build-renku-arm64-iso.sh` puts them after checking them against the signed `SHA256SUMS`. Through the local HaikuPorts repository they had to be re-vendored to "Haiku Project" (0020, 0042), which changes their SHA-256: release 2026.12.15.1's `renku_imagetranslators-1.0.0-1` was not the file of that name in RENKU Apps, and `verify-repo.sh` failed on it. The build's last step now checks every such package on the ISO and fails on a mismatch unless `RENKU_ALLOW_PACKAGE_MISMATCH=1`. |
| `0072-clipboard-input-source` | The keymap and Korean input follow the Mac's input source. The qemu-notch dylib sends it over renku_clipboard's connection (0065) as an item of a clip message of its own, `application/x-renku-input-source` (a message with no text and no picture changes no clipboard: either side from before ignores it): `keymap=<name>` makes that keymap from `/boot/system/data/Keymaps` current with `keymap -l` (as Keymap preferences does), `hangul=2|3` selects RENKU Apps' Korean input method in Korean mode with that layout, `hangul=0` puts it in English mode. koreanime is told through its looper in input_server, found by scripting as its Deskbar indicator finds it, with the messages the indicator sends. Which keymap a Mac input source is, is the dylib's table. |
| `0073-balloon-stats` | The balloon (0061) gave back free memory and inflated when asked, but the host could not know how far to ask. The driver now offers the statistics queue (`VIRTIO_BALLOON_F_STATS_VQ`): its buffer goes to the host, and each time the host gives it back (QEMU's `guest-stats-polling-interval`) the balloon thread fills it from `get_system_info()` -- total, free, available (free and cached, what the balloon can take) and cached memory, page faults -- and hands it over again. QEMU shows them as the balloon's `guest-stats`; the launcher takes what RenkuOS can spare when the Mac runs short of memory. |
| `0074-renku-mac` | A new user job, `renku_mac`, for what the Mac and RenkuOS tell each other through the home folder, in `~/config/cache/renku-mac/` -- a folder only the launcher makes, so it does nothing elsewhere. `locale`: the Mac's languages, formats and time zone, taken once for a home folder and only where nobody chose yet (a Locale or Time settings file wins), through `MutableLocaleRoster` as Locale and Time preferences do, the time zone also to the kernel; a Korean Mac starts RenkuOS in Korean (koreanime follows, 0055) in Seoul's time. `open/<name>`: an application to start by signature (or path), or bring to the front. `apps/list` and `apps/<n>.rgba`: the applications (system, preferences, non-packaged; not background ones) and their 128x128 icons, written again when that changes -- the Mac's shortcuts (`--mac-apps`, `tools/mac-apps.pl`). |
| `0075-crash-reports-to-mac` | A crash left nothing on the Mac, where a bug report is written. When `~/config/cache/renku-mac-crashes` exists (the launcher makes it), a team that crashed and is killed (or has a core file written) also gets debug_server's plain report -- the stopped thread and each thread's stack, the loaded images -- written there, under `.writing` first and moved in when whole. The launcher keeps it in `reports/crashes`, tells the Mac which application quit, and `--report` includes the last five. A team handed to the Debugger, or whose report the user saves, is left to that. |
| `0076-usb-disk-unmap` | The live session's system is a qcow2 overlay on QEMU's USB disk, and it only grew: `usb_disk` took no discards. It now serves `B_TRIM_DEVICE` with SCSI UNMAP (one block range a command, at most 1 GB, QEMU's default `max_unmap_size`) -- only for QEMU's own disk (INQUIRY vendor "QEMU"), as many real USB bridges answer UNMAP badly. The launcher attaches the overlay with `discard=unmap`. Nothing trims `/boot` by itself, `fstrim /boot` does it when asked: a trim two minutes after the boot was tried, and a guest under TCG stopped answering for good in one of three boots with it. |
| `0077-macfs-join-event-thread` | renku_macfs (0064, 0066) heard the Mac folder's changes on a thread it detached. An unmount -- every shutdown -- shut its socket and went on, and the add-on's code went away while the thread still slept or connected: userlandfs_server crashed, and debug_server's dialog for it kept the shutdown (and QEMU) waiting for a click. `macfs_destroy()` now joins the thread, which rests on a condition the unmount signals and publishes its socket before it waits on it: at most a connection attempt's 3 s. |
| `0078-no-crash-dialog-at-shutdown` | An application that crashed during a shutdown got debug_server's dialog, and the shutdown waited for a click: QEMU never quit (seen in CI with renku_windows). The registrar makes a port named "system:shutting down" while it shuts down; debug_server, finding it, kills a crashed team without asking (its report still goes to the Mac, 0075). renku_windows and renku_clipboard end with `_exit()` once they quit: their connection threads still used the application's lock while `main()`'s destructor took it away. |
| `0079-clipboard-files` | Files and folders on the clipboard, both ways. renku_clipboard (0065) sends Tracker's copied entries (its `r<dev>_<ino>` refs) as a tar archive, `application/x-renku-files`, up to 256 MB, with their paths as text when nothing else is; files coming from the Mac are put in `~/config/cache/renku-clipboard/` and on the clipboard as Tracker's copy, so a Tracker window pastes them. `--files` prints what is copied, `--copy-files` copies paths. The dylib does the same with the Finder's file URLs, unpacking into `~/Library/Caches/RenkuOS/Clipboard`. |
| `0080-window-menus-for-mac` | renku_windows (0067) reads a window's menu bar through its own scripting (`MenuBar`, `Menu`, `MenuItem`: label, enabled, marked, two submenu levels) and invokes an item for the Mac (`menus <token>`, `menu <token> <path>`), so in seamless mode the Mac's menu bar shows the front window's menus and choosing one there chooses it in RenkuOS. |
| `0081-drag-files-out` | renku_windows puts an unseen window of its own under the Mac's pointer once a press in a seamless window has left them all (`drag <x> <y>`); a drag carrying refs (Tracker's) coming over it is reported to the Mac (`dragged`), which starts a drag of file promises and lets go of RenkuOS's button, and fetches each item as a tar archive (`fetch`) once the Finder takes it. `renku_windows --drag-test <path>` drags a path as Tracker would, for the window test. |
| `0082-hvif-translator-only-hvif` | From air/OS (haiku#241, MIT): the HVIF translator claimed any data it was offered, so other translators' formats could be taken for icons; it now identifies only HVIF data. |
| `0083-virtio-console` | From air/OS (haiku#241, MIT): a `virtio_console` driver (multiport, named ports under `/dev/ports/`), the device manager probing PCI's "communications, other" class for it, and virtio's queue limit raised from 8 to 64. What vm_agent (0085) talks to the host through. |
| `0084-tracker-promised-files` | From air/OS (haiku#241, MIT): Tracker takes file promises (`B_PROMISED_FILES_PASTE`, PromisedFiles.h) -- files that exist only once asked for, as a SPICE client's drop gives them. |
| `0085-vm-agent` | From air/OS (haiku#241, MIT): `vm_agent`, a system server speaking SPICE's agent protocol over `com.redhat.spice.0` (UTM, virt-manager, any SPICE client): the clipboard both ways (text, images, files), the screen size following the window, files dropped on the window put on the Desktop. With no such port (the launcher's own setup) it quits within seconds and renku_clipboard (0065) does the work. `vm_cliptool` is its test tool. |
| `0086-shared-folder-over-webdav` | This port's own: vm_agent also bridges `org.spice-space.webdav.0` (UTM's "SPICE WebDAV" shared directory) to renku_macfs's line protocol on 127.0.0.1:2284 -- PROPFIND, ranged GET, whole-file PUT after a second idle, MKCOL, DELETE, MOVE, changes polled every 2 s -- and mounts it as /Mac (renku-mac-folder), so a shared directory is the same /Mac the launcher's share is. renku_macfs tries the bridge before 10.0.2.100. |
| `0087-airos-kernel-fixes` | From air/OS (MIT): the arm64 timer tick installed with `B_NO_LOCK_VECTOR` (every CPU's tick took one spinlock; on QEMU/HVF a sound player started and stopped in a loop panicked with "Failed to acquire spinlock"), and virtio_net's header size for VirtIO 1 devices (#257). Its three packagefs fixes are upstream now ([RenkuOS/Source#1675](https://github.com/RenkuOS/Source/pull/1675), #1676, #1677). |
| `0088-network-shares-smbfs` | From air/OS (MIT; libsmb2 LGPL-2.1): SMB2/SMB3 shares. `smbfs` (a userlandfs add-on, in userland_fs.hpkg next to renku_macfs) on libsmb2 6.2, mount_server keeping shares and mounting them at boot, and a "Network shares" page in Tracker's preferences plus the Mount menu. Passwords go in the key store. |
| `0089-clipper-clipboard-history` | Clipper from air/OS (MIT): clipboard history in the Deskbar -- text, styled text, pictures, files, searched, pinned, pasted back where it was opened from (hold Alt+V, or Shift+Alt+V). Its Alt+V filter is changed to act only while Clipper runs (checked once a second off the input thread), so until someone starts it paste is as before. |
| `0090-dark-mode` | Dark mode from air/OS (MIT, ee481831a8): a light and a dark appearance, each with its own palette, switched with Screen's "Dark mode" check box or `screenmode --dark-mode on\|off` (`screenmode --dark-mode` prints which). app_server keeps the flag in its shared memory (`ui_dark_mode()`, `set_ui_dark_mode()`; `ui_is_dark()` stays: what the colors look like); controls and the decorator lighten dark colors less; `B_COLORS_UPDATED` carries the colors replaced, so text in the old system colors is recolored. Deskbar's own icon switch (RenkuOS's) is kept rather than air/OS's. |
| `0091-airos-boot-time` | Boot time, from air/OS (MIT): the loader keeps four BFS blocks a volume (the last decompressed chunk of a package it now keeps through upstream's own `11729fc768`, which replaced air/OS's two-chunk version here), and reads an unaligned run in one firmware request; the post-mount device reprobe reuses its driver lists (689 directory walks down to 11 in air/OS's QEMU arm64 measure); app_server opens each font once while discovering them; package_daemon skips first-boot preparation a package does not need. Left out: what builds on air/OS changes this tree lacks (font metadata cache, ICU on demand, input_server lazy loading, packagefs deep nodes). |
| `0092-airos-memory` | Memory given back, from air/OS (MIT): empty slabs left by a burst go back over time, runtime_loader frees its large symbol caches after relocating, app_server returns freed bitmap pages and gives big bitmaps no growth reservation, and free memory is read from the page counters. |
| `0093-airos-hardening` | User land hardening, from air/OS (MIT): non-executable stacks, RELRO and BIND_NOW for what this tree builds, RELRO made read-only after relocation (also in prebuilt packages that carry it), the stack canary's first byte zero, symlink expansion bounded, `_FORTIFY_SOURCE` headers (unused unless a program asks), and the key store (SMB passwords, 0088) private: 0700/0600, no symlinks, a damaged database kept rather than wiped. |
| `0094-follow-mac-appearance` | renku_windows (0067) takes "appearance dark\|light" from the Mac and switches dark mode (0090) to match: the qemu-notch dylib sends it on connecting and when the Mac's appearance changes. `RENKU_FOLLOW_MAC_APPEARANCE=0` turns it off. |
| `0095-seamless-window-pixels` | In seamless mode, a window another covers in RenkuOS shows its own pixels there on the Mac: app_server's window capture from air/OS (MIT; 0fec0a7d2b, 5da6c97a3b, fixes from 5a13342fa6 and 310947c190) redraws a covered window offscreen; renku_windows marks covered windows (a fourth field) and answers `pixels <token>` with a PNG of the contents, which the dylib asks for when what shows of the window changes (five times a second at most, one at a time) and lays over the covered parts. Left out: air/OS's green "being captured" tab. After a capture only what was due on screen is drawn again, so the Mac's asking does not keep itself going. `RENKU_SEAMLESS_PIXELS=0` turns it off. |
| `0096-mac-folder-one-run` | `renku-mac-folder` runs one at a time (a lock in `/tmp`): under UTM the login's run (3 tries, for the launcher's folder) and vm_agent's (0086) start together, and the first removed `/Mac` at its end, now and then between the other's `mkdir` and its mounts. The mount point is made before each try, and removed only when nothing is mounted there. And `renku_macfs` asks vm_agent's `127.0.0.1` first on every mount: userlandfs runs its `main()` again in the same server, and a try before the bridge was up had left it asking only the launcher's `10.0.2.100`. |
| `0097-deskbar-dock-icon` | In seamless mode, the Mac's Dock shows Deskbar as the RenkuOS wordmark its menu shows (light-menu colours, on a light rounded square), drawn by `renku_windows` from Deskbar's own resources, instead of Deskbar's app icon. Only the icon sent to the Mac changes. |
| `0099-virtio-gpu-active-scanout` | virtio_gpu from air/OS ff1710390c: each mode gets a backing of its own size, and only the scanout's is wired; a new mode's resource is created, attached and shown before the old one is released (detached and unreferenced, its area freed only once the device answered). Replaces 0040's one framebuffer sized for 8K up front; 8K stays the largest mode. The update thread lets go of the command lock between frames, so a mode change waits a frame at most. |
| `0100-airos-arm64-lse-asid` | arm64 from air/OS: LSE atomics in the kernel and its add-ons where the CPU has them (1c7d0e4536; Apple Silicon under hvf and TCG's `-cpu max` do), and a new ASID's TLB flushed before it is published and installed, the outgoing map's reference dropped only after the switch (from 0acd2974ff, the parts this tree's locked ASID scheme has). |
| `0101-airos-vm-fixes` | VM from air/OS: a page run search lets the free page queues go every 8192 pages, one search at a time (0f9e2fc46b). Its page writer fix (12c3b12979) went when upstream fixed the same race at the root (`3bfe317f`). |
| `0102-airos-unused-vnodes` | VFS from air/OS 6fd366dc84: unused vnodes not used for 2 minutes are freed every 10 s while more than 8192 are unused, so a walk over a big tree (Tracker's folder sizes, `/Mac`, an SMB share) gives its memory back, for 0061 to return to the Mac. |
| `0103-airos-usb` | USB from air/OS: hub power-on delays overlapped and the root hub's connected ports debounced together (cc78329d33; this guest's ISO, disks, keyboard and tablet are all on xHCI root ports), and xHCI cancellation synchronized with completions queued or running (2d3c3c1dc9). |
| `0104-airos-screen-saver-filter` | screen_saver from air/OS 0eea51b2b0: the input_server filter builds only the settings code, not all of libscreensaver with libgame and libmedia. |
| `0105-airos-hidpi-polish` | Interface Kit from air/OS: menu shortcut modifiers drawn as keycaps in the menu font (db750a6187, 2e507884dc), not 11-pixel bitmaps, tiny at 2x. |
| `0106-renku-scroll-stop` | `renku_scroll` (0060) waits in `poll()` for half a second at most, not in `accept()` or `read()`: a stop by `shutdown()` of the listener did not always wake it, and the old thread kept port 2283, refusing every connection, while the device's next start could not take it. |
| `0107-renku-scroll-one-listener` | `renku_scroll` notes in the syslog what became of port 2283 (`socket`/`bind`/`listen` failing and why, "listening", `accept`/`poll` errors), each change once; its listener is non-blocking with `accept()` tried after every `poll()`; `Start()`/`Stop()` hold a lock, and only the first "renku scroll" thread of an input_server binds the port. (What desktop-e2e took for a device not listening was its own check, from 127.0.0.1 inside the guest; it now connects from 10.0.2.2, as the dylib does.) |
| `0108-boot-loader-system-driver-settings` | The live disk's `/boot` stayed at its image size (about 450 MiB) although `renku_grow_boot` (0046) had stretched its partition, too small for large packages such as gcc or rust_bin. BFS grows into the partition at mount time only when the `bfs` driver settings say `grow_to_partition`, and that early the kernel has only the settings the boot loader handed over, which it reads from the boot volume's `home/config/settings/kernel/drivers`. Since 0048 the live home folder is a volume of its own mounted over that directory, so `renku_grow_boot` wrote its setting to the home volume, where the boot loader never looks. The boot loader now also reads the boot volume's `system/settings/kernel/drivers` (before the home folder's, so a home folder file of the same name still wins) and closes the descriptors it opens for this; `renku_grow_boot` writes its setting there, keeps it while the file system is smaller than its partition, and removes it once the volume fills the partition, so it reaches no other BFS volume. A setting an older image left in the home folder is removed too. `tests/desktop-e2e.sh` boots the grown overlay once more and checks that `/boot` fills it, the home folder is intact and `renku_grow_boot` has nothing more to do. |
| `0109-early-power-button` | QEMU's power button pressed in the first seconds after the login -- before the desktop was up, as it is under TCG for a while after sshd answers -- shut nothing down: a black screen, Tracker, Deskbar and the login scripts (renku-mac-printers in `hey`) there for good. The registrar made its app server connection in `ShutdownProcess::Init()`, in its own looper; connecting asks the app server for the desktop, whose creation launches the input_server through BRoster, that is through that same looper: each waited for the other. The shutdown worker makes the connection now, and an application launched while it waits goes where `GetShutdownApps()` would have put it: the input_server, launched for that first desktop, refuses to quit at a shutdown and, taken for a user application, cancelled it. renku-mac-printers bounds each `hey` and `launch_roster` with `timeout`, and stops when the shutdown kills its `hey` instead of starting the next one for the shutdown to wait on. `tests/desktop-e2e.sh` presses the power button right after the login in a boot of its own, and in the grown boot with no wait for the login to settle. |
| *(0110 retired)* | `0110-network-device-handler-deadlock` kept a datalink's setup from waiting for the device's receiving thread, which held `receive_lock` while TCP's handler waited for the interface's lock. Upstream [`46e1e1ff09`](https://github.com/RenkuOS/Source/commit/46e1e1ff09) ("network/stack: don't hold the receive lock while a handler runs") removes the same deadlock at its root. |
| `0111-mac-camera` | The Mac's camera, as a video input: QEMU cannot hand a Mac's built-in camera to the guest (it is no USB device QEMU could claim). `mac_camera.media_addon`, "Mac Camera", is a physical video input -- media_addon_server makes its node at start, and it is the default video input -- that, once started, connects to 10.0.2.100:2287, asks for the size its consumer took (640x480 at 30 fps unless asked for another) and turns the YUYV frames that come back into B_RGB32; stopped, it hangs up. The launcher has QEMU start `tools/qemu-notch/camera` (AVFoundation) for each such connection, only when macOS already lets the Terminal use the camera (`RENKU_CAMERA`, as `RENKU_MIC`), or `tools/camera-test.pl`'s colour bars (`RENKU_CAMERA=test`); otherwise a line saying why there is none, which the add-on writes to the syslog. CodyCam, to see it, is on the image and in the Deskbar. Its shape follows `video_producer_demo` (Be Sample Code License) and `usb_webcam`. `tests/desktop-e2e.sh` has CodyCam show the test pattern, finds its bars on the screen, and checks the camera is let go when CodyCam quits. |
| `0112-full-screen-across-displays` | Full screen on a Mac with several displays spans them all (the qemu-notch dylib: QEMU's view shows the full-screen display's part, a window of the dylib's each other one's), and RenkuOS knew nothing of displays: a centered window landed across the gap between two, the Deskbar in the far corner. renku_windows (0067) takes `displays <w> <h> <l> <t> <r> <b>` -- the main display's part of a w x h screen -- into `~/config/settings/renku_primary_screen` (`displays none` removes it) and has the Deskbar placed again; `BPrivate::primary_screen_frame()` (`PrimaryScreen.h`) reads it back, for a screen of that size only, for `BWindow::CenterOnScreen()`, `BAlert`'s position, and the Deskbar's size, position, drag regions and switcher. The Deskbar's placement starts from that frame's left top rather than (0, 0). |
| `0113-userlandfs-quit-with-volume-mounted` | At every shutdown the registrar asks userlandfs_server, a background application, to quit with `/Mac` still mounted: no unmount comes first, and its destructor deleted the notification port before the file system (whose deletion is what runs a FUSE add-on's `destroy()`, until which its own threads may still notify through that port), then unloaded the add-on right before the team ended anyway. On 2026.12.15.6 (before 0077) renku_macfs's thread, woken by `destroy()`, still ran the add-on's code while it was unloaded: "Thread N of /system/servers/userlandfs_server renku_macfs entered the debugger: Segment violation", with a busy guest, and its dialog held up the shutdown. The server now deletes the file system before the port and leaves the add-on loaded for the team's end, so a thread an add-on fails to stop is no crash at shutdown; renku_macfs passes nothing on once an unmount began, and a mount after an unmount in the same server starts its event thread afresh (it ended at once before, `sQuitting` still set). |
| `0114-virtio-gpu-virgl` | OpenGL on the Mac's GPU ([docs/virgl-plan.md](../docs/virgl-plan.md)), the kernel half: `virtio_gpu` negotiates `VIRTIO_GPU_F_VIRGL`, reads the host's capability sets and publishes each device at `/dev/misc/virgl/<n>` too, where a handle is a 3D context with an ioctl interface (`headers/private/graphics/virtio/virtio_gpu_3d.h`, after Linux's `virtgpu_drm.h`) for Mesa's virgl winsys: 3D resources whose backing is an area to clone, transfers both ways, command stream submission, all done when the ioctl returns -- fenced (the host's GPU idle too), or, after `VIRTIO_GPU_3D_SET_UNFENCED` (what Mesa's winsys asks for), once the host has run them, with `VIRTIO_GPU_3D_WAIT` waiting for its GPU; a handle's resources and context go with it. A device that offers virgl refuses a display open when another `virtio_gpu` is there, so app_server ends on the 2D one (`RENKU_GPU=virgl` gives the guest both: a virgl device's scanout reaches QEMU as a GL texture, which screendumps, seamless and damage rectangles cannot see). The device, now published at two paths, is initialised once. `virgl_probe` has the host clear a render target through a hand-encoded command stream and checks the pixels it reads back. |
| `0115-mesa-virgl-on-image` | The image had no OpenGL renderer: mesa came with haikuwebkit but not `mesa_swpipe`, so every BGLView said "No OpenGL renderer available!". `mesa_virgl` (in `packages/`, built by [`tools/mesa-virgl`](../tools/mesa-virgl/build.sh) from Mesa 22.0.5 -- the image's mesa -- with HaikuPorts' patchset and [its own patch](../tools/mesa-virgl/patches/0001-haiku-virgl.patch), packaged by the guest's own `package`) brings the "Virgl" add-on: Mesa's virgl over 0114's ioctls -- the host's GPU with `RENKU_GPU=virgl` (on a Mac, ANGLE over Metal), Mesa's softpipe otherwise or with `LIBGL_ALWAYS_SOFTWARE=1` (the system's "Software Pipe" first, if installed) -- and `glprobe`, which draws a triangle in a BGLView and checks the pixels. The Mesa patch: a virgl winsys for Haiku (vtest's, protocol 2, with the ioctls for its socket), hgl passing its context to `flush_frontbuffer` and choosing a depth/stencil format the screen has (virglrenderer has `S8_UINT_Z24_UNORM`, not the `Z24_UNORM_S8_UINT` hgl named), virgl's GLES tweaks at driconf's defaults (BGRA emulated on a GLES host), no shader disk cache without build ids. |
| `0116-glteapot-on-image` | The minimum image has no demos. With OpenGL drawing now (0115) -- on the host's GPU with `RENKU_GPU=virgl` (0114), with softpipe otherwise -- GLTeapot, Haiku's own OpenGL demo (built against `mesa_devel` and `glu_devel`, which RenkuPorts has), is in Deskbar's Demos menu, and `glu`, which it needs, on the image. `tests/window-e2e.sh` with `RENKU_GPU=virgl` checks its window is a shaded picture drawn on the host. |
| `0117-balloon-report-free-pages-only` | Every boot's serial log, CI and Mac alike, had `vm_page_allocate_page_run(): Failed to allocate run of length 512 (976896 1048576) in second iteration (align: 2097152 boundary: 0)!` ten seconds in and again after each 64 MiB freed (Build ISO run 50417354016: 2 to 24 a boot). It is 0061's free page reporting: a pass takes free memory in 2 MiB runs aligned to 2 MiB, each looked for above the last (`low_address`), until none is left -- so every pass ends on a run that cannot be found, the first number being where the last one ended; one line a pass whatever the RAM size or fragmentation, and nothing (framebuffer, driver buffer) ever went without memory for it. And before giving up, `vm_page_allocate_page_run()`'s second iteration took cached pages too: each pass dropped the file cache in every 2 MiB above the last free run that held only free and cached pages, and reported it -- file data to be read from disk again, not memory RenkuOS had no use for. `VM_PAGE_ALLOC_FREE_ONLY` (new) has it look at free pages only, with no second iteration and no warning when there is no run; the reporting pass asks with it, every other caller is as before, warning included. |
| `0118-welcome-window` | A new user's first desktop said nothing of what RenkuOS does with the computer it runs on. Welcome (`src/apps/welcome`, in Deskbar's Applications) says it in a line or two each -- one clipboard, files dropped on the window, seamless mode, the Mac folder, R AppMarket (with a button that opens it), and that closing the window keeps the session while Deskbar's Shutdown shuts RenkuOS down -- in the style of RenkuOS's own windows (an icon stripe and a bold header, as SoftwareUpdater has). Korean or English, the first in Locale preferences, following a change while it is open; on Linux (`~/config/cache/renku-mac/host`, from the launcher) without what only a Mac has. `data/launch/user`'s `renku-welcome` job starts it once for a home folder (until `~/config/settings/renku/welcome` is there), on the desktop after the restart `renku_grow_boot` asks for on a new overlay rather than under its alert. renku_mac (`0074`) writes back the token the launcher puts in `~/config/cache/renku-mac/launcher` as `.../desktop`, so the launcher knows the desktop is up: it says so, and notifies the Mac on a first start. |
| `0119-virtio-9p-host-folder` | A folder of the host as a volume over virtio-9p (QEMU's `-fsdev local` + `virtio-9p-pci`), the way Linux guests mount one: the only way QEMU shares a folder on a Mac host (virtio-fs needs virtiofsd, which is Linux-only). Haiku had the device ID and nothing else, and no 9P client was found in HaikuPorts or the Haiku forks looked at (air/OS among them); this is the port's own. `drivers/misc/virtio_9p` publishes each device as `/dev/misc/virtio_9p/<n>` (reading it gives the mount tag; the device manager probes virtio-9p-pci, which has no PCI class of its own, for `/dev/misc` by its IDs, as 0083 does virtio-serial) and carries 9P messages (`VIRTIO_9P_TRANSACT`, four in flight, up to 512 KiB each); `file_systems/9p` (`mount -t 9p`) speaks 9P2000.L over it, read-write -- create, mkdir, unlink, rmdir, rename, symlinks, links, chmod, chown, truncate, utimes, statfs, `read_pages`/`write_pages` -- names (UTF-8) as the host has them, 64-bit offsets, nothing cached in the guest. Host-side changes are seen at the next look (9P has no notifications). `renku-mac-folder` mounts a device tagged `renku_mac[:<name>]` as `/Mac` (instead of renku_macfs) and any other tag as `/<tag>`; the launcher offers them with `RENKU_MAC_FOLDER_9P=1` and `RENKU_9P_FOLDER`. `tests/desktop-e2e.sh` checks `/host9p` both ways, a 40 MB file included. |
| `0120-multi-audio-48khz-default` | Sound under QEMU on a Mac stuttered several times a second, in a window, in seamless mode and headless alike. The multi_audio node took the highest rate the device offers, and QEMU's HDA codec offers up to 96 kHz; at 96 kHz the 8 KB buffer QEMU's `hda-codec.c` moves the stream through lasts 21 ms, and QEMU throws it away whenever it is full (`hda_audio_overrun`), which also made the guest's sound clock run some 14% fast, so a stream from the network ran dry about 30 times a minute. A 48 kHz sine played in the guest and captured with QEMU's `wavcapture` jumped 403 times a minute in a window (489 headless); no `-audiodev` setting helped. `select_sample_rate()` takes 48 kHz when the device has it (the highest rate otherwise): 0 jumps a minute headless. Settings saved before hold the old default as if chosen, so their rates are left out once; the node then marks its settings (`renku:rate chosen`) and keeps a rate chosen in Media preferences. |
| `0121-virtio-block-requests-in-flight` | `virtio_block` had one request on the device at a time: `do_io()` queued it and waited for it, so the I/O scheduler's other requests waited too, however many the queue had room for. It now keeps up to 64 in flight, each in a slot of the command buffer's page with its own header and status byte, and completes each from the interrupt (`IOOperation`s are finished with `OperationCompleted()`, which may be called there). A request that finds no slot or no room in the queue waits for one. Four readers at once, 4 KiB each, from the boot disk under hvf: 79 -> 144 MB/s (with `0122`). |
| `0122-gicv2m-msi` | arm64 had no MSIs: every PCI device shared the four legacy PCI interrupts. QEMU gives a guest no GICv3 ITS under hvf, but a GICv2m MSI frame, which ACPI's MADT lists: `arch_int_init_gicv2m()` finds it and registers an `MSIInterface`, a device raising SPI n by writing n to the frame. The virtio devices take an MSI-X vector per queue, HDA an MSI. `arch_int_assign_to_cpu()` routes an SPI to the CPU chosen (GICv3 `GICD_IROUTER`), so device interrupts are spread over the CPUs. The launcher now starts as many vCPUs as the Mac has performance cores (at most 8, `RENKU_SMP` to choose; falling back to 4, 2 and 1 as before). |
| `0123-app-server-neon-bilinear` | Bilinear scaling of bitmaps had SIMD only on x86 (MMX/SSE). On arm64 `ColorTypeRgb` and `ColorTypeRgba` interpolate a pixel's four channels at once with NEON, the same arithmetic, so the same pixels (`renku_drawbench --check`): scaled opaque bitmaps 7088 -> 8300 a second, scaled bitmaps with alpha 4903 -> 7110. Still through `BilinearDefault`, so on several cores at once. |
| `0124-renku-drawbench` | `renku_drawbench`: how fast app_server draws (fills, alpha, text, lines, bitmaps, scaled bitmaps, and their geometric mean), into a bitmap that accepts views, so with no screen, over SSH; `--check` prints a checksum of what each test drew instead. `tests/perf-bench.sh` records its total as `draw_ops`. |
| `0125-virtio-event-idx` | The virtio bus now does `VIRTIO_RING_F_EVENT_IDX` for a driver that asks for it: the device is notified only when it wants to be (each notification an exit to the hypervisor), and interrupts only once the driver has taken all it completed. `virtio_net` and `virtio_block` ask for it. It needs `virtio_pci` to tell the device which features the driver took, which upstream `795d52a6` does (it was `0126` before): sending from the guest through QEMU's user network 43 -> 67 MB/s. |
| *(0126 retired)* | `0126-virtio-pci-driver-features` had `virtio_pci` write the features the driver accepted into `driver_feature_select`/`driver_feature` rather than the device's read-only `device_feature` registers, so that a modern device learns of them (`0125` needs that). Upstream [`795d52a6`](https://github.com/RenkuOS/Source/commit/795d52a6) ([RenkuOS/Source#1029](https://github.com/RenkuOS/Source/pull/1029)) is the same fix. |
| `0127-arm64-profiler-stack-trace` | `arch_get_stack_trace()` and `arch_debug_get_interrupt_pc()` returned nothing on arm64, so `profile` put every tick of a program in the commpage and found no kernel function. They now walk the frame records, from the current frame and through the thread's iframes (kernel stack up to the next iframe, user stacks with `user_memcpy()`). `profile -a -k -f` found what `0128`-`0133` fix. |
| `0128-arm64-idle-poll` | Under hvf a CPU in WFI is a host thread asleep, and waking it for an interrupt takes tens of microseconds, at every step of work that moves between CPUs (a network stream). `arch_cpu_idle()` now polls `ISR_EL1` for a while before WFI, adapting per CPU like Linux's guest halt polling (50-200 us, none for a CPU that sleeps long). Receiving from the Mac about 70 -> 113 MB/s; QEMU while the guest is idle 1.3% -> 2.6% of a core. |
| `0129-tcp-immediate-ack` | The acknowledgement owed once two full segments arrive went through the stack's timer thread (a timer set to 0), which had to wake up and take the endpoint's lock; it is now sent right away. Receiving 92 -> 105 MB/s. |
| `0130-arm64-userland-lse-atomics` | User land used load/store-exclusive loops for every atomic operation: libgcc's switch to the LSE instructions is a flag hidden in each image that only its Linux build sets (the kernel and its add-ons have had it since `0100`). The kernel puts it in the commpage, every image exports its flag's address from `init_term_dyn.c`, and the runtime loader sets it after relocating the image. An atomic add 3.8 -> 1.8 ns, 4 threads on one counter 8.8 -> 6.8 ns. |
| `0131-app-server-neon-fills` | `gfxset32()` (solid fills) stores 32 bytes at a time on arm64: `renku_drawbench` `fill` +25%, same `--check` checksums. Its NEON `blend_line32()` (alpha fills, x3.2) went when upstream did the same (`3a2a6f84b8`). |
| `0132-libroot-arm64-string-routines` | memcmp, memrchr, stpcpy, strchr, strchrnul, strcpy and strrchr from Arm Optimized Routines v26.07 (MIT, like `memcpy.S`) in libroot instead of musl's and Haiku's C, next to the memchr, strlen and strnlen (`aed7558028`) and strcmp and strncmp (`21196aef06`) upstream took from the same routines; the kernel and the boot loader keep theirs. Checked against plain C at every alignment and length to 200, strings ending at an unmapped page. strlen x2.4, strcmp x4.2, strchr x3.2, strcpy x3.4, memcmp x1.9, memchr x4 (strlen, strcmp and memchr measured before upstream had them). |
| `0133-block-cache-changed-blocks` | Every BFS operation is a sub transaction of a long cache transaction, and `cache_start_sub_transaction()` looked at all of that transaction's blocks each time, though only those changed in the ending sub transaction need anything: 23% of creating an empty file. A transaction now lists those (what `get_writable_cached_block()` handed out, what was discarded) and falls back to all blocks after anything else (end, abort, detach, the first start). 2000 files made and deleted: -14%. |
| `0134-ipv4-before-unrouted-ipv6` | Since upstream's net_server does SLAAC (`1b68f9f066`), the guest takes the site-local prefix QEMU's user network advertises (`fec0::/64`), `getaddrinfo()` returns AAAA records too, and `BNetworkAddress` took the first IPv6 address on purpose: on a Mac without IPv6 a connection to a dual-stack host went nowhere (pkgman could not refresh RENKU Apps, behind Cloudflare: "Operation would block" after 60 s; curl, trying the next address, worked). netresolv's RFC 6724 sorting did nothing on Haiku (its policy table comes from a BSD sysctl); it now sorts with RFC 6724's default table, so a global IPv6 destination reached from a site-local (`fec0::/10`) or unique-local (`fc00::/7`) source comes after IPv4, and `BNetworkAddress` takes the first address of that order. With a global IPv6 address and a route, IPv6 stays first. |
| `0135-vm-area-commitment-in-pages` | `compute_area_page_commitment()` returns pages (its callers multiply by `B_PAGE_SIZE`), but bytes for an area without page protections: 16 MB committed for every page in use. `cut_area()` took that path for the second area of a split, before giving it its page protections, so a `MAP_FIXED` mapping into a large `PROT_NONE` reservation (Chromium) committed 1 GB for 64 pages in use behind the hole, until the next `mmap()` failed. It now returns pages, and `cut_area()` adjusts both commitments once both areas have their page protections (otherwise the second area, whose own protection bits are cleared, counted only its resident pages and dropped the commitment of untouched writable ones). Tested in a live VM: the 1 GiB `mmap()` after each kept hole failed in round 3 or 7 before, never in 24 rounds after; with 256 MiB writable kept behind each hole it now fails where RAM and swap run out (round 26) instead of never. |
| `0136-deskbar-width-follows-ui-scale` | Deskbar saves its width in pixels and clamps it on the next start to between the minimum and twice the minimum, both of which grow with the UI scale: a width saved at 200% came back at 100% as the maximum, twice as wide. It now saves the minimum with the width (`minimumWidth`) and scales the width by how the minimum has changed. |
| `0137-arm64-unmap-empty-map` | When app_server releases a shared bitmap during an R AppMarket update, MADV_REMOVE visits every mapping of its cache. Skip an empty ARM64 translation map under its lock. Descending without a root table panicked at `ProcessRange` on 2026.12.19.3. See [the seamless regression test](../tests/appmarket-unmap.md). |

## Which patches are candidates for a RenkuOS/Source PR

Most of this patch set is this port's own: build-profile config
(`@minimum-anyboot` for arm64, package lists, repository definitions) and
packaging for this image specifically. That is not upstream material --
nothing to send anywhere. A handful of patches are different: they fix a
real bug in RenkuOS/Source's own code, found here only because this port
exercises arm64 and QEMU/hvf harder than most testing does, and a fix
belongs upstream whether or not this port exists. Separated out for PR
prep:

**Already sent upstream** -- the list `tools/patch-upstream.py` reads is
[`upstream-prs.tsv`](upstream-prs.tsv) (add a line there when a PR is
sent); the daily Patches upstream workflow reports each PR's state and fails
once one is merged:

| Patch | PR |
| --- | --- |
| *(0013 retired)* `0013-kernel-sock-nonblock` | [RenkuOS/Source#1670](https://github.com/RenkuOS/Source/pull/1670) (merged; patch retired) |
| *(0026 retired)* `0026-vm-free-shadowed-modified-pages` | [RenkuOS/Source#343](https://github.com/RenkuOS/Source/pull/343) (merged; patch retired) |
| *(0036 retired)* `0036-packagefs-stat-detached-node` | [RenkuOS/Source#1675](https://github.com/RenkuOS/Source/pull/1675) (merged; patch retired) |
| `0051-pci-io-bar-port-address` | [RenkuOS/Source#1671](https://github.com/RenkuOS/Source/pull/1671) |
| `0087-airos-kernel-fixes` (packagefs only) | [RenkuOS/Source#1676](https://github.com/RenkuOS/Source/pull/1676) (`UnpackingDirectory.cpp`), [#1677](https://github.com/RenkuOS/Source/pull/1677) (`LastModifiedIndex.cpp`) (merged; that part retired) |

**Flagged in the notes above as upstream material, not yet sent:**

| Patch | Where the bug actually is |
| --- | --- |
| `0134-ipv4-before-unrouted-ipv6` | netresolv's `reorder()` sorting nothing without the BSD sysctl's policy table, and `BNetworkAddress::SetTo(host, ...)` taking IPv6 first whatever getaddrinfo() ordered: with upstream's SLAAC, a host whose only IPv6 address is site-local or unique-local connects to the IPv6 address of a dual-stack server and gets nowhere -- libnetwork and libbnetapi, any architecture, any network without IPv6 routing that advertises a prefix. |
| `0135-vm-area-commitment-in-pages` | `compute_area_page_commitment()`'s callers all multiply by `B_PAGE_SIZE`, but the function returned bytes for an area without page protections, and `cut_area()` asked before the second area had its page protections. Upstream has both. |

**Look like the same kind of genuine, non-port-specific bug, but have not
been reviewed with upstreaming specifically in mind -- worth a second
look before deciding:**

| Patch | Where |
| --- | --- |
| `0027-vfs-unlock-io-context-before-free` | `vfs_new_io_context()` not destroying the context's lock before freeing it on an allocation failure -- generic VFS code, any architecture. |
| `0054-virtio-block-discard` | Not a bug: discard support for `virtio_block`, useful to any VM host with thin disks. |
| `0057-print-to-mac` (`ServerFont.cpp` only) | `GetGlyphShapes()` turning quadratic outline segments into the wrong cubics -- app_server, any architecture. |
| `0109-early-power-button` (registrar only) | A shutdown asked for before the first desktop exists deadlocks the registrar and the app server (`ShutdownProcess::Init()` connects to the app server from the registrar's looper), and an input_server launched during a shutdown cancels it (taken for a user application) -- any architecture. |
| `0113-userlandfs-quit-with-volume-mounted` (`UserlandFSServer.cpp` only) | userlandfs_server, asked to quit with a volume mounted (every shutdown), deleted its notification port before the file system whose `destroy()` stops the add-on's threads, and unloaded the add-on while such a thread could still run -- any architecture, any FUSE add-on with threads of its own. |
| `0061-virtio-balloon-free-page-reporting` (with `0117`) | The virtio balloon driver that was never attached, and free page reporting (taking free pages only, `VM_PAGE_ALLOC_FREE_ONLY`) -- any VM host. |
| `0063-virtio-gpu-damage-updates` | Not a bug: `virtio_gpu` sending only the rectangle that changed, from upstream's damage reports -- any VM host. |
| `0119-virtio-9p-host-folder` | Not a bug: a virtio-9p driver and a 9P2000.L file system, a folder of the host as a volume -- any QEMU host. |
| `0120-multi-audio-48khz-default` | multi_audio's `select_sample_rate()` choosing the highest rate: 96 kHz on QEMU's HDA codec, which QEMU's 8 KB codec buffer does not keep up with -- any QEMU host with intel-hda. |
| `0121-virtio-block-requests-in-flight` | Not a bug: `virtio_block` keeping many requests on the device -- any VM host. |
| `0122-gicv2m-msi` | Not a bug: MSIs through a GICv2m frame, and SPIs routed to a CPU -- arm64 on QEMU (hvf, or KVM on a GICv2 host). |
| `0123-app-server-neon-bilinear` | Not a bug: app_server's bilinear scaling with NEON -- arm64. |
| `0125-virtio-event-idx` | Not a bug: `VIRTIO_RING_F_EVENT_IDX` in the virtio bus, for `virtio_net` and `virtio_block` -- any VM host. |
| `0127-arm64-profiler-stack-trace` | `arch_get_stack_trace()`/`arch_debug_get_interrupt_pc()` unimplemented, so the profiler sees nothing -- arm64. |
| `0128-arm64-idle-poll` | Not a bug: adaptive polling before WFI -- arm64 virtual machines. |
| `0129-tcp-immediate-ack` | Not a bug: the acknowledgement for two full segments sent at once rather than through the timer thread -- any architecture. |
| `0130-arm64-userland-lse-atomics` | Not a bug: user land's atomics with the LSE instructions -- arm64. |
| `0131-app-server-neon-fills` | Not a bug: `gfxset32()` with NEON -- arm64. (Its `blend_line32()` fix is upstream's `3a2a6f84b8` now.) |
| `0132-libroot-arm64-string-routines` | Not a bug: Arm Optimized Routines' string functions in libroot -- arm64. |
| `0133-block-cache-changed-blocks` | Not a bug: sub transactions in time with what changed, not the transaction's size -- the block cache, any architecture. |

Everything else in the table above is this port's own: arm64 build-profile
work, packaging, and config that only matters because this is a stripped
`@minimum-anyboot` image for arm64 specifically.

## Use

```sh
../build-renku-arm64-iso.sh
```

applies every patch in `patches/`, stages `packages/*.hpkg` into the
generated directory's `download/` (where 0009's zstd packages and 0014's
WebPositive set need to be), and builds `@minimum-anyboot`. It is
idempotent in the sense that matters: it always starts from a fresh
checkout of the pinned commit, so there's no tree to half-patch.

Applying the patches by hand against some other RenkuOS/Source checkout
(for `@minimum-mmc` instead, say) works the same way `git apply` always
does:

```sh
for p in patches/*.patch; do git -C /path/to/haiku apply "$p"; done
cp packages/*.hpkg /path/to/generated.arm64/download/
```

## Verified

The build script now pins RenkuOS/Source commit
[`e2d39e62de9c134d5f03eafc3e6cb5d295f9b172`](https://github.com/RenkuOS/Source/commit/e2d39e62de9c134d5f03eafc3e6cb5d295f9b172)
(2026-12-25), 676 commits past `4e920a21cf`, with the same buildtools
commit. Upstream has merged 0013 and 0036 (our PRs #1670 and #1675) and
the packagefs part of 0087 (#1676, #1677), which are retired. Upstream's
own UI scale (#1235) is what 0037 and 0039 now set; its frame buffer
damage reports (`f21704cbdb`) are what 0063 now builds on, sending only
the rectangle that changed; 0101 and 0131 lose what upstream fixed the
same way (`3bfe317f`, `3a2a6f84b8`), 0132 what it took (strcmp, strncmp);
0049, 0092, 0093, 0099, 0114 and 0122 were merged by hand next to
upstream's changes. The live image builds and passed desktop-e2e under
QEMU 11.1 (`hvf`) on this Mac but for `--open`, the same host matter as
below.

Before that, the build script pinned RenkuOS/Source commit
[`4e920a21cfb255dd71b69c149d82dd7fad4fe7db`](https://github.com/RenkuOS/Source/commit/4e920a21cfb255dd71b69c149d82dd7fad4fe7db)
(2026-12-21), 1177 commits past `ba4356ca6d`, with the same buildtools
commit. Upstream has taken over 0024 and 0056 (our PRs #1672 and
#1673), 0110 and 0126, which are retired; 0054, 0087, 0091, 0092, 0093,
0095, 0103, 0109, 0121 and 0132 were merged by hand with what upstream
changed next to them (see their notes). Upstream's IPv6 autoconfiguration
made a dual-stack server unreachable from a Mac without IPv6, which
`0134` fixes. Both images build; the live one passed desktop-e2e under
QEMU 11.1 (`hvf`) on this Mac but for `--open`, whose check expects one
line of output and got the launcher's note that this Mac has no QEMU with
virgl as well (a host matter: the same with any image).

Before that, the build script pinned RenkuOS/Source commit
[`ba4356ca6dd0fb38fdee2cae164bd33be7b67ac7`](https://github.com/RenkuOS/Source/commit/ba4356ca6dd0fb38fdee2cae164bd33be7b67ac7)
(2026-12-10), 1841 commits past the previous pin, and the haiku/buildtools
commit RenkuOS/Source's CI pins (`33d46bf5c3`). Upstream had taken over a
large part of this set in the meantime: 0004, 0005, 0009, 0010, 0017, 0019,
0021, 0023, 0025, 0026, 0031 and 0032 are retired (see the table above), and
0006, 0027 and 0040 keep only what upstream does not do. Upstream also
replaced the arm64 HaikuPorts repository with its own
(`renkuos.freemyip.com/repo/renkuosports/arm64`, "plain" URL layout) and
added a second one, RenkuPorts, for WebKit; curl, wget, tar, gzip, zstd,
openssh, openssl3, dav1d, libavif1.0, noto_sans_cjk_kr and sqlite now come
from there, so only `rappmarket` and `renku_imagetranslators` are left in
`packages/`. The build script fetches the repository's packages eight at a
time (the server allows a few hundred KB/s per connection) and the
RenkuPorts ones against their SHA-256 list.

Both images build. The live one (457 MB, up from 307 MB: WebKit brings mesa
and llvm12_libs, and the image is 450 MB now) was booted under QEMU 11.1.4
(`hvf`) from a fresh overlay with `run-qemu-renku-arm64.sh --live`: the
clock reads the real date (upstream's EFI time), app_server picks 2560x1664
on a 29x19 cm display, 224 dpi, UI scale 2; the first-login grow notice
restarts the guest and `bfs: grew "RenkuOS" from 230400 to 8385024 blocks`;
sshd accepts a key, `curl https://example.com` answers 200, WebPositive
loads that page with CJK text, R Chromium starts its browser, GPU and
renderer processes, and the guest's home folder is mounted on the Mac over WebDAV.

Previously re-derived against RenkuOS/Source commit
[`4e5de412da344adf76bb2fa5bb68c8b970e961a3`](https://github.com/RenkuOS/Source/commit/4e5de412da344adf76bb2fa5bb68c8b970e961a3)
(2026-11-06). 154
commits had landed on top of the previous pin; two touched a file one of
these patches also touches. `0018-tcp-spawn-unbound` turned out to be
upstream already -- `96d06c2e46` ("tcp: _Spawn() resets local address") is
the identical fix, cherry-picked from mainline Haiku, so that patch is
gone. `0005-arm64-pl031-rtc` needed regenerating, not removing: an
unrelated commit (`2fe0ded501`, cacheable memory ranges for ACPI) adds its
own new field to `arch_kernel_args` at the exact point this patch's own
`pl031_rtc` field used to go, so the old diff's context no longer matched;
the field now sits just ahead of it instead, same struct, same semantics.
On a clean checkout of that pin all 19 remaining patches apply,
`@minimum-anyboot` builds, and

Re-derived once before that, against RenkuOS/Source commit
[`f45bcca17e2279288a3a466ed4ed22667dd31ceb`](https://github.com/RenkuOS/Source/commit/f45bcca17e2279288a3a466ed4ed22667dd31ceb)
(2026-10-28). On a clean checkout of it all 20 patches (0018 included, not
yet redundant) applied, `@minimum-anyboot` built, and
the ISO, attached as the only USB disk under QEMU (`hvf`, `virtio-gpu-pci`,
`intel-hda`), boots to the desktop: the PL031 clock reads the real date,
the `hda` driver loads and its streams are set up, `sshd` answers on port
22, and Deskbar > Shut down powers the guest off and ends QEMU by itself.
Another tree may not take the patches; `build-renku-arm64-iso.sh` says so
rather than leaving a half-patched tree.

They were first derived against commit
[`47367b99ab8af5934adb4e709e9c0eaeb6485255`](https://github.com/RenkuOS/Source/commit/47367b99ab8af5934adb4e709e9c0eaeb6485255)
(2026-09-03), built from that commit and booted under QEMU (`qemu-system-aarch64`, `hvf`,
`-device intel-hda -device hda-duplex`) on Apple Silicon:

```
HDA: Detected controller @ PCI:0:3:0, IRQ:38, type 8086/2668
hda: HDA v1.0, O:4/I:4/B:0, #SDO:1, 64bit:yes
loaded driver /boot/system/add-ons/kernel/drivers/dev/audio/hmulti/hda
```

`ls /dev/audio` shows `hmulti`, and R Spectrum - a spectrum analyzer that
takes the system's audio input - reports `96000 Hz  48 bands  peak -78.0
dBFS` instead of `No audio input device`.


## Installable media on arm64

`patches/0004-arm64-anyboot.patch` makes `@minimum-anyboot` build for arm64,
which gives what the profile gives on x86: one file that boots and that you
install *from*, onto a separate disk.

```sh
../build-renku-arm64-iso.sh       # applies the patches and runs both jam
                                   # steps below itself; shown separately
                                   # here only to name the quirk
jam -q -j8 haiku-boot-cd          # see the quirk below
jam -q -j8 '@minimum-anyboot'     # -> haiku-minimum-anyboot.iso
```

The result is a hybrid: an ISO9660 image with a UEFI El Torito entry, and at
the same time an MBR-partitioned disk carrying a real BFS partition and an
ESP.

```
MBR signature 0xaa55
  part0  type 0xeb  bootable  offset 4194304   300.0 MiB  (BFS, "Haiku")
  part1  type 0xef            offset 318767104   2.8 MiB  (FAT32, ESP)
El Torito boot img : 1 UEFI -> /esp.image
```

That BFS partition is the point. `haiku_loader` has no iso9660 driver, so it
can never read a system off a pure ISO9660 medium - a plain `@minimum-cd`
ISO starts the loader and then stops at *"Cannot continue booting (Boot
volume is not valid)"*, before any kernel exists. Here the loader finds a
filesystem it can read on the same medium and boots normally. DriveSetup on
the running system shows it: the ISO appears as a disk whose partition 0 is
Be File System, mounted at `/boot`.

### Installing from it

Verified end to end under QEMU on Apple Silicon, the anyboot ISO attached as
USB storage and an empty 8 GB disk as the target:

1. DriveSetup: initialise the target with a **GUID Partition Map**, create a
   64 MiB partition of type *EFI system data* formatted FAT32, and a
   Be File System partition over the rest.
2. Installer: install onto the BFS partition. It reports
   *"Installation completed. Boot sector has been written to ..."*
3. Copy the boot loader into the new ESP - the Installer does not do this on
   EFI:

   ```sh
   mountvolume -all
   cp -r "/haiku esp/EFI" "/new fat vol/"
   ```

4. Detach the medium and boot the disk. `/boot` is then the installed BFS
   volume, and `ps` shows `media_server` and `media_addon_server` running.

The raw `.image` / `.mmc` medium from `@minimum-mmc` works the same way and
is still the better choice for writing to an SD card.

### Two things to know

- **Attach the disk over USB, not AHCI.** QEMU's `edk2-aarch64` firmware has
  no SATA driver, so with `-device ahci` it finds no boot device at all and
  drops to the UEFI Shell with `map: No mapping found`. Haiku itself sees the
  AHCI disk fine once booted - it is the firmware that cannot start from it.
- **Run `jam haiku-boot-cd` before `@minimum-anyboot`.** `haiku-boot-cd.iso`
  is an `RmTemps` target, so the previous run deletes it and the next one
  fails with `failed to open ISO file`. This is an upstream quirk, not
  something these patches introduce - the TODO comment in `AnybootImage`
  already refers to it.

## Known limitation: no audio/video in WebPositive

`haikuwebkit`'s `buildMediaEnginesVector()` (`Source/WebCore/platform/graphics/MediaPlayer.cpp`)
registers Cocoa, GStreamer, Media Foundation and HolePunch media engines, but
none for Haiku -- `PlatformMediaEngineClassName` is defined for
`PLATFORM(HAIKU)` but never used to register one. `installedMediaEngines()`
comes back empty, so every `canPlayType()` returns nothing and WebPositive
cannot play HTML5 audio or video (YouTube: "this browser can't play this
video"). Confirmed present in HaikuWebKit 1.9.19 and 1.9.26 on x86; the
arm64 image here ships 1.10.0 from the same codebase and almost certainly
has the same gap, though it has not been tested directly.

This is a HaikuWebKit source defect, not something `0014` or any package
staged in `packages/` can fix -- `haikuwebkit` here is consumed prebuilt,
never compiled from source. Fixing it means patching HaikuWebKit itself and
rebuilding the `haikuwebkit`/`haikuwebkit_devel` packages, which is a
separate undertaking from this image. (Found and being fixed for x86 in a
parallel session; worth checking whether that fix reached 1.10.0 before
reinvestigating here.)

## Known limitation: SSH password authentication

`ssh`/`sshd` work -- key-based login verified end to end, host machine to
guest, through the `hostfwd=tcp::2222-:22` `run-qemu-renku-arm64.sh` already
sets up. Password authentication does not: every password is rejected,
confirmed with `sshd -d -d -d` showing `mm_answer_authpassword: sending
result 0` for a password just set with `passwd` seconds earlier.

Cause: Haiku's own `crypt()` (`src/system/libroot/posix/crypt/crypt.cpp`)
uses a Haiku-specific scrypt-based hash (`$s$<n>$<salt>$<hash>`), and its
actual password store is a registrar service reached by BMessage, not a
POSIX shadow file -- `getspnam()` is a compatibility shim over that, not a
real file read. OpenSSH's password path (`auth-passwd.c` /
`openbsd-compat/xcrypt.c`) is written for the POSIX shadow-file model, and
the mismatch is deep enough that it is not a one-line fix; not attempted
here. Key-based login is unaffected and is the supported way in with this
image.

## License

MIT

## AI disclosure

These patches were prepared with Claude.
