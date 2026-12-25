# RENKU arm64

[한국어](README.ko.md)

[RenkuOS](https://github.com/RenkuOS/Source) built for `arm64`, so it runs
natively on Apple Silicon under Hypervisor.framework instead of emulating
the x86 image.

## Quick start

```sh
./qemu-renkuos.sh
```

starts RenkuOS in one step, with nothing to build or download by hand. It
installs QEMU with Homebrew if it is missing, fetches the launcher, downloads
the live ISO from the latest release (gzip'd, a fifth smaller; again only
when a newer release exists), and boots it with `--live` in macOS full screen over the whole
display, the notch strip included. Data and the persistent overlay live in
`~/Library/Application Support/Renku` (delete
`renku-arm64-live-overlay.qcow2` there to reset the system, and
`renku-arm64-live-home.qcow2` to reset the home folder -- see
[Home folder](#home-folder)). Extra arguments pass to
`run-qemu-renku-arm64.sh` (`--window`, `--bridged`, ...);
`FOREGROUND=1` keeps QEMU attached to the terminal; `--channel`, `--rollback`
and `--fetch-only` are its own (see [Updates](#updates)). Needs only Homebrew and
the Xcode Command Line Tools -- no Docker. A downloaded ISO is checked
against the SHA-256 GitHub records for the release's file, and one that
differs is not booted. `./qemu-renkuos.sh --status` shows what is there --
the release and whether a newer one is out, the disks and what they take
on the Mac, whether RenkuOS is running -- and downloads nothing.

### The first start

What the first start does, it says as it goes:

```
==> Downloading RenkuOS 2026.12.19.1 (the live image, a few hundred MB; once)
  Live image  170 MB of 389 MB   44%  14 MB/s  about 16 s left
    Unpacking it
==> Checking the image
    It is the one released: it matches the SHA-256 in its list signed with this project's key.
==> Booting RenkuOS live, full screen over the notch. Cmd+F leaves full screen.
Started (log: ~/Library/Application Support/Renku/qemu.log).
==> First start: your home disk, then the first boot (a minute or two)
    Home disk made: your files, settings and apps live there, and stay when RenkuOS is updated.
==> RenkuOS is ready (74 s)
    It asks to restart once, to give its disk the whole virtual drive: let it.
    The Welcome window on the desktop after that shows what RenkuOS and this Mac share.
```

Every download -- the live image, the blocks of a new release
(`tools/iso-delta.pl`), the QEMU with virgl -- shows its size, how far it
has come and the time left (`tools/progress.pl`): one line that updates
itself in a terminal, a line at each quarter in a log (CI's, or `--status`
piped somewhere), with no terminal escapes. The first start follows the
first boot in the terminal until RenkuOS's desktop is up (the launcher's
`desktop:` line, once `renku_mac` answers it: `0118`); Ctrl-C stops
following and RenkuOS goes on. The Mac also shows a notification when
the desktop is up, on that first start only.

The first desktop of a new home folder opens **Welcome** (`0118`): one
clipboard, dropping files on the window, [seamless](#seamless), the
[Mac folder](#mac-folder), R AppMarket (with a button that opens it), and
shutting down -- that closing the window keeps the session, and Deskbar's
Shutdown shuts RenkuOS down -- each in a line or two, in RenkuOS's own
window style. It is in Korean or English, whichever comes first in Locale
preferences (it follows them if they change while it is open, as when
RenkuOS takes the Mac's languages), and on Linux leaves out what only a
Mac has. It shows once for a home folder (`~/config/settings/renku/welcome`
says it did) -- on a new overlay, after the one restart RenkuOS asks for
to give its disk the whole virtual drive, not under that alert. Deskbar >
Applications > Welcome opens it again.

## What this adds over plain RenkuOS/Source

RenkuOS/Source already builds and boots on arm64 by itself -- nothing here
patches the arm64 port. What this directory adds is everything the
`@minimum-mmc`/`@minimum-anyboot` build profiles leave out on any
architecture, plus a few fixes that only bite on arm64:

| | Plain RenkuOS/Source (arm64) | With `arm64-patch/` (this directory) |
|---|---|---|
| Audio | None at all -- no `/dev/audio`, no `media_server` | Full stack: recording and playback |
| Browser | Not built | WebPositive |
| Command line | No `curl`, `wget`, `tar`, `gzip` | All included |
| System clock | Starts at 1970 every boot (so TLS fails) | Reads the real-time clock |
| Installable medium | `@minimum-anyboot` does not build for arm64 at all | Builds, boots, and installs to a disk |
| Korean / Japanese / Chinese text | Draws as empty boxes | A bundled font covers it |
| R Chromium | Missing kernel fixes it needs | Included |
| SSH | Not on HaikuPorts for arm64 at all | `sshd` runs at boot |
| App installer | None | R AppMarket on the image |
| Package repositories | No root certificates; the configured HaikuPorts repository has no arm64 packages | Certificates included; the RENKU Apps repository is preconfigured |
| HaikuPorts packages | packagefs cannot read zstd packages, which is nearly all of them | Read and installed normally |
| Kernel stability | Panics when a TCP connection is torn down mid-timer, or while the network goes down | Fixed |

The technical detail -- exactly what each patch changes and why -- is in [`arm64-patch/README.md`](arm64-patch/README.md).

## Requirements

- A Mac (Apple Silicon for native speed; Intel works too, under emulation)
- Docker Desktop, with Settings > General > "Use Virtualization Framework" ON
- `brew install qemu`

Or a Linux arm64 machine, to run it (not to build the ISO): see below.

## Linux (arm64)

The same launchers run RenkuOS on a Linux arm64 host -- a Raspberry Pi 5, an
Ampere or Graviton server, an arm64 laptop -- under KVM:

```sh
sudo apt install qemu-system-arm qemu-efi-aarch64 qemu-utils qemu-system-gui \
  netcat-openbsd perl curl xclip            # Debian, Ubuntu, Raspberry Pi OS
sudo dnf install qemu-system-aarch64 qemu-img edk2-aarch64 qemu-ui-gtk \
  nmap-ncat perl curl xclip                 # Fedora
sudo pacman -S qemu-system-aarch64 qemu-img edk2-aarch64 qemu-ui-gtk \
  openbsd-netcat perl curl xclip            # Arch Linux ARM
./qemu-renkuos.sh                           # or ./run-qemu-renku-arm64.sh --live
```

Neither script installs anything on Linux: a missing package is named, with
the command for this distribution, and nothing runs with sudo. Data lives in
`~/.local/share/renku` (`$XDG_DATA_HOME/renku`).

- **KVM** when `/dev/kvm` is usable (`-cpu host`, and the host's own
  interrupt controller, `gic-version=host`: GICv2 on a Pi 5, GICv3 on a
  server). Without it (no KVM in the kernel, not in the `kvm` group, an x86
  machine) it runs under TCG, several times slower, and says why.
- **The window** is QEMU's own (GTK; SDL when QEMU has no GTK), full screen
  unless `--window` (Ctrl-Alt-F toggles it), the guest at the screen's size
  (from `xrandr`, else the connected panel's mode, else 1920x1080; `RENKU_RES`
  sets it). Its close button is off, because closing it would pull the
  power: shut RenkuOS down from its Deskbar, or press Ctrl-C in the terminal,
  which asks the guest to shut down as on a Mac. Without a desktop (over
  SSH) or with `--headless` there is no window; `RENKU_VNC=127.0.0.1:1`
  serves the screen over VNC instead.
- **The clipboard** (text and pictures, both ways) goes through
  `tools/linux-clipboard.py` with `xclip` (X11) or `wl-clipboard` (Wayland);
  without either it is off and the launcher says so.
- **Memory** defaults to half of the host's, at most 8 GB (a Pi 5 may have
  4 GB in all); `RENKU_MEM` sets it. **Sound** goes to PipeWire, PulseAudio
  or ALSA with a window, nowhere without.
- **`--restore`'s clean copies** are reflinks on Btrfs or XFS, and full copies
  on ext4 (a Pi's), as large as the overlay.
- **`--bridged`** attaches a second NIC to the bridge `RENKU_NET_BRIDGE`
  (`br0`) through QEMU's bridge helper, with no sudo once two things are
  set up: the bridge allowed in `/etc/qemu/bridge.conf` (`allow br0`), and
  the helper allowed to make network devices -- Debian and Ubuntu ship it
  without, so once: `sudo setcap cap_net_admin+ep
  /usr/lib/qemu/qemu-bridge-helper`. The launcher checks the bridge, the
  helper and `bridge.conf` before QEMU starts, and says which one is missing.
- `~/RenkuOS` is `/Mac` in RenkuOS, printing goes to the host's CUPS, and
  notifications use `notify-send`, as on a Mac. What needs the Mac's
  dylib -- full screen over the notch, [seamless](#seamless), [dropping
  files](#dropping-files), smooth
  trackpad scrolling, the Finder mount of the [shared folder](#shared-folder),
  the camera -- is off on Linux, with a line saying so.

CI boots the live ISO this way on GitHub's `ubuntu-24.04-arm` runner --
under TCG, as those runners have no `/dev/kvm`: headless (`tests/boot-smoke.sh`, `tests/desktop-e2e.sh`), and in QEMU's
GTK window on Xvfb (`tests/linux-window-e2e.sh`: the window, the screen's
size, the clipboard through xclip, a clean copy on ext4 and `--restore`),
and fetches the latest release with `qemu-renkuos.sh --fetch-only`.

KVM itself runs on a Mac instead, with `tests/kvm-lima.sh some-live.iso`
(an M3 or later, macOS 15 or later, and Lima's `limactl`): an Ubuntu 24.04
VM of its own with nested virtualization, so with a `/dev/kvm`, QEMU 8.2
from apt, and in it `tests/boot-smoke.sh` and `tests/desktop-e2e.sh` (all
of it) under KVM -- `-accel kvm -cpu host -M virt,gic-version=host`, which
was GICv3 there -- and `--bridged` on a bridge of the VM's own (a dummy
port, dnsmasq on it): the launcher naming the `setcap` above while Ubuntu's
helper had no capability, then the guest's second NIC taking a lease
there and its sshd answering on it, all as the user. That is KVM nested in
Apple's hypervisor, where every exit costs far more than on hardware: it
shows the launcher's KVM path works, not how fast it is (the boot took
about as long as under TCG in the same VM, 22 s to the Deskbar; the
guest's disk writes ran at 2-12 MB/s against 240 MB/s under TCG on CI's
runner, and in one of three runs desktop-e2e lost its SSH connection
during a 300 MB write for it; idle, QEMU used a tenth of a core). Not tried yet: real hardware -- a
Raspberry Pi 5 (GICv2), an arm64 server -- and `--bridged` onto a real
LAN.

## Current ISO

Two variants come out of the same patched tree (see `0042` in
[`arm64-patch/README.md`](arm64-patch/README.md)):

- `renku-arm64.iso` -- the USB install medium. Write it to a USB stick and
  install from it onto a disk; R Chromium comes later, fetched by the
  installed system's own first boot once it has network (`0041`).
- `renku-arm64-live.iso` -- the live medium: R Chromium already on it, no
  Installer (`0042`-`0044`), run straight off the medium. This is what
  [MacRenkuOS](https://github.com/rainygirl/MacRenkuOS) (the `renkuos`
  command) boots, through `run-qemu-renku-arm64.sh --live`.

Both are attached to the
[latest GitHub release](https://github.com/rainygirl/renkuos-arm64/releases/latest)
as `renku-arm64-current.iso` and `renku-arm64-live-current.iso`; MacRenkuOS
fetches the latter by that name, so a release must keep it.

Both are built on RenkuOS/Source `e2d39e62de`, whose kernel unlocks the
cache that `madvise(MADV_FREE)` used to leave locked, so a `munmap()` after
it no longer panics with "double lock". The RENKU Apps packages on them are
the very files RENKU Apps publishes (`0071`; `tools/pkgman-packages.sh
check-iso` checks an ISO): R AppMarket 1.2.6-2, the Korean input method
(koreanime) 1.2.0-1, the image translators 1.0.0-1 and, on the live image,
R Chromium 154.0.8036.0-35. Everything else from RENKU Apps is installed
with R AppMarket or `pkgman`.

## Building the ISO

```sh
./build-renku-arm64-iso.sh                                          # -> ./renku-arm64.iso (USB install)
RENKU_LIVE_BUILD=1 ./build-renku-arm64-iso.sh renku-arm64-live.iso   # -> ./renku-arm64-live.iso (R Chromium included)
```

First run takes a few hours, most of it the cross-toolchain. Once it exists:

```sh
SKIP_CROSS_TOOLS=1 ./build-renku-arm64-iso.sh
SKIP_CROSS_TOOLS=1 RENKU_LIVE_BUILD=1 ./build-renku-arm64-iso.sh renku-arm64-live.iso
```

reuses it and takes much less time -- building both variants only redoes
the image-assembly step, not the compile, since that is all that differs
between them.

## Trying it in QEMU

Do this before plain `./run-qemu-renku-arm64.sh`: on a fresh checkout there is
nothing installed yet, so booting without `--install` first just creates an
empty disk with no OS on it.

```sh
./run-qemu-renku-arm64.sh --install
```

boots the ISO with an (empty) disk attached, created automatically the
first time. Then, inside the guest:

1. **DriveSetup**: select the target disk, `Disk > Initialize > GUID
   Partition Map`. Create a ~64 MiB partition, type *EFI system data*,
   format FAT32. Create a second partition with the rest of the disk, type
   *Be File System*, format it.
2. **Installer**: install from `Haiku` onto the Be File System partition
   you just created.
3. **Terminal**, to put the boot loader where EFI firmware looks for it
   (the Installer does not do this step):
   ```sh
   mountvolume -all
   cp -r "/haiku esp/EFI" "/efi/"
   sync
   ```
4. **Shut the guest down properly** -- Deskbar menu > Shutdown > Power
   off. This matters: an installed Haiku disk that loses power before its
   write-back cache is flushed can come up with a corrupted boot loader or
   a corrupted system package on the *next* boot. A normal shutdown avoids
   it entirely, and this port powers QEMU off by itself when you do.
   Closing the QEMU window, Cmd-Q and Ctrl-C now do the same (see
   [Quitting and resuming](#quitting-and-resuming)) -- with a guest built from this
   tree; this step still matters during the install itself, from the
   installer medium's own (older) image.

After that, `./run-qemu-renku-arm64.sh` (no `--install`) boots the installed
disk directly. `--headless` drops the window (serial console only); the
disk (`renku-arm64-vm.img`) persists between runs either way.

It starts full screen (Cmd-F toggles it; `--window` starts in a window
instead). Full screen covers the
whole display, the strip beside a MacBook's camera notch included: macOS keeps
QEMU's own full screen below the notch, so the script injects
`tools/qemu-notch/libqemu-notch.dylib` (built on first run). QEMU still goes
into a normal macOS full screen -- its own Space, Cmd-Tab and swipes reach
other apps -- and the dylib moves its view into a window over the whole
screen inside that Space. The guest is offered the display's own resolution
(2560x1664 on a 13" MacBook Air) and its real size in the EDID, so R Retina
(UI scale Automatic) picks 2x itself. `RENKU_RES=WxH` overrides the
resolution, `RENKU_GUEST_SCALE=2` doubles it, `RENKU_NOTCH=0` turns the
dylib off.

The firmware no longer waits 5 seconds for a key before starting the boot
loader, half of a boot under hvf: RenkuOS answers on the network about 4
seconds after the launch. `RENKU_FW_WAIT=5000` brings the wait back, for the
firmware's menu (Esc). `--status` shows the disks, the last clean copies and
reports, and whether a QEMU runs, without starting one.

## Seamless

![RenkuOS's Terminal and Deskbar as windows of their own on a MacBook Air, in front of a browser (blurred)](docs/seamless.png)

`--seamless`, or View > Seamless (Control-Command-S) at any time, turns each
of RenkuOS's windows into a window of its own among the Mac's (`0067`): its
yellow tab and border are RenkuOS's own, with nothing of the Mac's around
them, and RenkuOS's desktop is gone. A RenkuOS window opening, moving or
closing does the same on the Mac; clicking one gives it the focus in both,
and the keys go to it. RenkuOS's screen is the Mac's (below the menu bar,
beside the Dock), a pixel for a pixel, and the Deskbar is a window like
the rest. With more than one display it spans them all, at the scale of
the sharpest, so a window can be moved from one to another (a window left
in a gap between displays is not seen). The Mac's menu bar shows the menus
of the RenkuOS window in front (`0080`), between QEMU's application menu
and View; choosing an item there chooses it in RenkuOS
(`RENKU_SEAMLESS_MENUS=0` keeps QEMU's menus). Files and folders dragged
out of a Tracker window onto the Finder, the Desktop or any Mac app that
takes files are copied there (`0081`, up to 256 MB an item). Control-Command-S again
brings QEMU's window back. When RenkuOS restarts (the first start's
restart too), QEMU's window shows the boot, and seamless mode comes back
with the desktop.
`RENKU_SEAMLESS=0` leaves it out.

Each Mac window carries its RenkuOS window's title (Mission Control, the
Window menu). QEMU's Dock icon, and with it Cmd-Tab's, is the icon of the
RenkuOS application in front, and its Dock menu lists RenkuOS's
applications and their windows -- minimized ones too, marked as the Mac
marks them -- and brings the one chosen to the front. (Cmd-Tab still shows
one entry for all of RenkuOS: an entry an application would take a process
of the Mac's each.)

## Several displays

Full screen on a Mac with more than one display covers them all: RenkuOS's
screen spans the displays as they are arranged in System Settings >
Displays, the one QEMU went full screen on at its own resolution and the
others at the same scale (7680x4320 in all at most). That display shows its
part through QEMU's window; each other one shows its part through a window
of the dylib's over its menu bar, and the pointer, clicks and files dropped
there go to RenkuOS there -- a window can be dragged from one display to
another. A gap between displays of different sizes is part of the screen
too, and what is there is not seen. RenkuOS knows which part is the main
display's (`0112`): windows that center themselves, alerts and the Deskbar
go there. A display plugged in or out spans RenkuOS's screen again, or
brings full screen back to one display; the other displays' windows hide
while another app is in front. `RENKU_DISPLAYS=1` keeps full screen on one
display. It works through seamless mode's connection, so not with
`RENKU_SEAMLESS=0`.

## Mac shortcuts

RenkuOS's applications can be the Mac's to start (`0074`):

```sh
./qemu-renkuos.sh --mac-apps     # or renkuos --mac-apps
```

makes, in `~/Applications/RenkuOS`, a shortcut for each of them --
"WebPositive (RenkuOS)", "StyledEdit (RenkuOS)", ... with its icon -- that
Spotlight, Launchpad and the Dock start like any Mac application: it opens
that application in RenkuOS, in seamless mode, starting RenkuOS first when
it is not running. The list comes from RenkuOS while it runs (it has to
have run once), and the shortcuts follow what is installed from then on;
delete the folder to remove them. `--open=<signature>` does the same from a
terminal (`--open=application/x-vnd.Haiku-WebPositive`).

## Keyboard

Command works as it does on the Mac: Cmd-C, Cmd-V, Cmd-Q and the rest reach
RenkuOS as its shortcut key (QEMU's `swap-opt-cmd`), and Option is the
Windows key. While the pointer is outside the window, Command combinations
go to QEMU's own menu instead (Cmd-Q, Cmd-F). `RENKU_SWAP_CMD=0` keeps
QEMU's mapping, Command as the Windows key.

RenkuOS's keymap follows the Mac's input source (`0072`): pick French,
German, Dvorak or another layout on the Mac and RenkuOS takes its own (its
Mac variant where it has one, as "French (Mac)"), and the Mac's Korean input
turns on RenkuOS's Korean input method (see [Korean input](#korean-input)).
It is told when the input source changes and each time RenkuOS starts, so a
keymap picked in RenkuOS's Keymap preferences lasts until then.
`RENKU_INPUT_SOURCE=0` leaves RenkuOS's keyboard alone.

## Dropping files

Files and folders dragged from the Finder onto the QEMU window are copied
into the RenkuOS folder window they were dropped on (`0062`), or onto the
Desktop when no folder window is there, through the share (not the Mac's
mount of it, which this does not need); a name already there gets " 2" and
so on. Symbolic links are left out. `RENKU_DROP=0` turns it off.

## Clipboard

RenkuOS's clipboard and the Mac's are one (`0065`): text, styled text (RTF
both ways, so bold stays bold), pictures (PNG), and files and folders
(`0079`: copied in the Finder, pasted in a Tracker window, and the other
way round, up to 256 MB at a time). A copy on either side can
be pasted on the other at once -- RenkuOS sends its changes as they happen,
the Mac's are looked at twice a second. In RenkuOS's Terminal,
`renku_clipboard --copy` and `--paste` work as `pbcopy` and `pbpaste`.
`RENKU_CLIPBOARD=0` turns it off. (It no longer needs SSH: `--clipboard` is
still accepted and changes nothing.)

Clipper (Applications, from air/OS: `0089`) keeps a history of what was
copied, on either side: start it, then hold Cmd+V (or press Shift+Cmd+V)
for the list beside the pointer -- search, pin, and paste an older clip
back into the window you were in. A quick Cmd+V pastes as ever. Its settings
can start it with RenkuOS; until it runs, Cmd+V is untouched.

## Files to the Mac

The other way round: whatever is put in the "To Mac" folder on RenkuOS's
Desktop -- a file, or a folder with everything in it -- is moved to the
Mac's Downloads folder once it has stopped changing, and taken out of "To
Mac" (a name already there gets " 2" and so on). `RENKU_TO_MAC_DIR` is
another folder to move them to, `RENKU_TO_MAC=0` turns it off.

## USB devices

`RENKU_USB` hands USB devices of the Mac to RenkuOS, by vendor:product;
`RENKU_USB=list` shows them:

```sh
RENKU_USB=list ./run-qemu-renku-arm64.sh
RENKU_USB="046d:0942" ./run-qemu-renku-arm64.sh
```

A device need not be plugged in yet. macOS keeps a device its own drivers
use -- a USB stick (eject it in the Finder first), a keyboard -- and QEMU then
cannot take it; some devices are only released to a QEMU run as root.

## Printing

The Mac's printers are RenkuOS's printers: at every boot the launcher hands
RenkuOS the list from the Mac's CUPS, and each printer is set up there as it
is named on the Mac, the Mac's default as the default (`0057`). A page goes
to the Mac's CUPS as a PDF -- the one format macOS prints on every printer
-- from a driver of this port's own, which writes the page's drawing as it
is, not a picture of it: sharp at any size, its text (Hangul too) can be
searched and copied. Print To File makes a PDF in RenkuOS itself.
`RENKU_PRINTERS=0` leaves the printers in RenkuOS as they are.

## Notifications

RenkuOS's notifications -- a download done, a copy finished -- show in the
Mac's Notification Center too (`0058`; progress ones stay in RenkuOS). The
first one may make macOS ask whether the Terminal (or whatever starts the
launcher) may show notifications. `RENKU_NOTIFY=0` turns it off,
`RENKU_NOTIFY_CMD` is a command to run instead, given the title, the text
and the app. On the first start (a home disk made for it) the launcher
also says "RenkuOS is ready" once the desktop is up, through the same
notifications (see [The first start](#the-first-start)).

## Microphone

RenkuOS gets a microphone input when macOS already lets the Terminal (or
whatever starts the launcher) use the microphone; asking does not show a
dialog. `RENKU_MIC=1` asks macOS for it -- the dialog appears once, and the
next launch has the microphone -- and `RENKU_MIC=0` never gives RenkuOS one.

## Camera

RenkuOS has a video input, "Mac Camera" (`0111`), that is the Mac's camera;
CodyCam (Applications, and the Deskbar) shows it. QEMU cannot hand a Mac's
built-in camera to RenkuOS -- it is no USB device QEMU could claim -- so the
launcher sends its picture over a connection of its own, and only while an
app in RenkuOS shows it: the camera, and its light, are off otherwise. As
with the microphone, RenkuOS gets the camera when macOS already lets the
Terminal (or whatever starts the launcher) use it, and finding out shows no
dialog. `RENKU_CAMERA=1` asks macOS for it -- the dialog appears once --
and `RENKU_CAMERA=0` never gives RenkuOS one. `RENKU_CAMERA=test` gives it
colour bars instead, no camera at all (what the tests use, on Linux too).

## Sound device

`RENKU_AUDIO_DEVICE=virtio` gives RenkuOS QEMU's virtio-sound instead of the
emulated Intel HDA (`0070`, a new driver): a quarter of the latency
(102 ms from the mixer to the output, HDA 258 ms), no clicks when the guest
is busy, and about a third less of QEMU's CPU time while sound plays --
measured into a file, not yet through the Mac's speakers, which is why HDA
is still the default. It has no volume of its own; RenkuOS's mixer sets
it. The microphone works the same way as with HDA.

## OpenGL on the Mac's GPU

RenkuOS's OpenGL (`0114`-`0116`: Mesa's "Virgl" renderer, GLTeapot in
Deskbar's Demos) draws on the Mac's GPU by default on an Apple silicon Mac
with macOS 15 or later -- through virtio-gpu's virgl and ANGLE over Metal,
about three times as fast as in software (240 fps against 73 on an M4 Pro).
Elsewhere, and wherever that cannot be had, it draws in software (2D).

**What it costs: with virgl, quitting does not save the session.** QEMU
cannot save virgl's state, so closing the window, Cmd-Q or Ctrl-C shut
RenkuOS down, and the next start boots afresh (see
[Quitting and resuming](#quitting-and-resuming)). To keep quitting and
resuming instead, turn virgl off for this Mac:

```sh
./qemu-renkuos.sh --gpu 2d      # or renkuos --gpu 2d; --gpu auto (the default) or virgl turns it back on
```

A session saved in 2D before is picked up in 2D, once, when virgl becomes
the default: quitting that run shuts RenkuOS down, and the next start has
OpenGL on the Mac's GPU.

Homebrew's QEMU cannot do this, so the launcher downloads a QEMU of this
project's own (`qemu-virgl-macos-arm64.tar.gz`, about 20 MB, published with
each release) into `qemu-virgl/` next to it, takes it only as the
release's signed `SHA256SUMS` gives it, and downloads it again only when a
release changes it. Where it cannot be had -- offline the first time, a
release without it, macOS before 15 -- RenkuOS starts in 2D with Homebrew's
QEMU and the launcher says why. When virgl does not get RenkuOS to its
desktop -- QEMU cannot open its OpenGL display, the boot hangs, or no
desktop comes within four minutes -- the launcher starts it again, once, in
2D, and says why in one line. `--headless`, `--install`, `--bridged` and
Linux hosts stay 2D. The screen stays the usual one; nothing else changes.
In RenkuOS, `glprobe` shows which renderer draws; `LIBGL_ALWAYS_SOFTWARE=1`
asks for software.

With `run-qemu-renku-arm64.sh` directly it is `RENKU_GPU=auto` (the
default), `virgl` or `2d`, or `--gpu=2d` (the same download, for the live
image's release or else the latest); `RENKU_QEMU_DIR` takes a QEMU of your
own instead, as tools/qemu-virgl/build.sh builds it (in 2D unless
`RENKU_GPU=virgl`). That QEMU is QEMU (GPL-2.0) with
virglrenderer and libepoxy (MIT), ANGLE (BSD-3-Clause) and the libraries
they use; the bundle carries each one's license in `LICENSES/` and its
source in `SOURCES`. Details: [docs/virgl-plan.md](docs/virgl-plan.md).

## Shared folder

While the guest runs, its home folder (`/boot/home`) is mounted on the Mac
as a network volume named **RenkuOS** (Finder > Locations), read-write,
with no login -- files dragged into it land in the guest, and the other way
round. The guest serves it over WebDAV (`0047`, `renku_webdavd`), reachable
from this Mac only, and `run-qemu-renku-arm64.sh` mounts it once the guest
answers and unmounts it when QEMU exits. `RENKU_SHARE=0` turns it off.

Every run puts the share at a new random URL
(`http://127.0.0.1:2280/<key>/RenkuOS/`), which the launcher hands to the
guest over a channel only the guest can reach, so other programs on the
Mac cannot open it by guessing. Links inside the home folder that point
out of it are not followed. An image from before this serves the whole
boot volume at `/RenkuOS/` as it used to, and the launcher mounts that.

After the Mac wakes from sleep, a mount that no longer answers while the
guest itself does is unmounted and mounted again.

## Mac folder

The other way round from the shared folder: a folder of the Mac is a volume
of RenkuOS (`0064`), on its Desktop as **Mac** and at `/Mac` -- `~/RenkuOS`,
made on the first start, or the folder `RENKU_MAC_FOLDER` names (the volume
then takes its name). Files put there on either side show up on the other
within a couple of seconds, in RenkuOS's open folder windows too, without
opening them again (`0066`). Only RenkuOS reaches it, and only that folder:
links in it that lead out of it are not followed. `RENKU_MAC_FOLDER=0`
turns it off.

`RENKU_MAC_FOLDER_9P=1` shares the same folder through QEMU's own virtio-9p
instead (`0119`): faster, and with the Mac's file modes, but a file the Mac
side adds or changes shows up in an open RenkuOS folder window only when it
is opened again. `RENKU_9P_FOLDER=<folder>` shares one more folder that way,
as `/<its name>`. With either, quitting shuts RenkuOS down instead of saving
the session: QEMU saves none while the guest has a 9P folder mounted.

## Home folder

The live session's home folder is on a disk of its own,
`renku-arm64-live-home.qcow2` next to the overlay. A new release replaces
the overlay (it belongs to one ISO), but not this disk, so files, settings
and browser profiles stay. The launcher creates it empty (64 GB at most,
growing as it is written; `RENKU_HOME_SIZE` changes that); on the first boot
RenkuOS makes a volume of it, copies its own home folder there and mounts it
on `/boot/home` from then on (`0048`). What a newer release adds to the home
folder is copied over too. `RENKU_HOME_VOLUME=0` keeps the home folder in
the overlay, as before. Images from before this ignore the disk.

Apps installed with pkgman or R AppMarket live in the overlay, so a new
release, or a reset overlay, starts without them; RenkuOS keeps their names
in the home folder (`~/config/settings/renku/apps`) and installs them again
on the first login after that, with a notification (`0052`). An app that
cannot be installed then (no network, gone from the repository) stays on
the list and is tried again at the next login.

Those apps are also checked for updates, a few minutes after login and then
once a day: when a repository has a newer version, a notification names it,
and clicking it runs `pkgman update` for them in a Terminal (`0052`).

Files deleted in the guest give their space back to the Mac at the next
boot: RenkuOS discards the home volume's free space then (`fstrim`, `0054`),
and QEMU drops those parts of the home disk. The system volume takes
discards too (`0076`), but only when asked: `fstrim /boot` in Terminal gives
back what was installed and removed, instead of leaving it in the overlay
until the next release.

`--status` also says what RenkuOS's files take on the Mac, and how much
`--clean` would free: with RenkuOS shut down, it removes what an
interrupted download or copy left, the copies `--restore` set aside, and
reports, crash reports and serial logs more than 30 days old
(`RENKU_CLEAN_DAYS`) -- never a disk, its clean copy, a saved session or a
downloaded update.

```sh
./qemu-renkuos.sh --clean        # or renkuos --clean
```

## Language and time zone

A new home folder starts in the Mac's languages, formats and time zone
(`0074`): a Mac in Korean starts RenkuOS in Korean, with the Korean input
method selected, in Seoul's time. RenkuOS takes them once, and only what
nobody chose there yet -- Locale and Time preferences decide from then on.
`RENKU_MAC_LOCALE=0` leaves RenkuOS in English and UTC.

## Korean input

RenkuOS shows Hangul out of the box, and types it once Korean is the
language: choose 한국어 in Locale preferences and the Korean input method
(`koreanime`, `0055`) is selected at once -- the Deskbar shows 가/A, and the
Hangul/English key, right Alt or Shift+Space switch between them. With any
other language it stays out of the way (Deskbar > keyboard menu still
offers it).

It also follows the Mac (`0072`): switching the Mac to 한국어 2-Set (or 3-Set)
selects it in Korean mode, with 2-beolsik (or 3-beolsik final); switching
the Mac to ABC or another layout puts it in English mode.

## Sleep and the clock

The guest's clock stands still while the Mac sleeps (or QEMU is paused),
and RenkuOS reads the clock QEMU gives it only when it boots. After a sleep
the launcher sets the guest's clock to the Mac's, through `renku_webdavd`
with the same key as the shutdown request (`0047`); an image from before
this keeps the time it had.

## Time Machine

The launcher keeps out of Time Machine's backups what can be made again:
the ISO, the live overlay (when the home folder is on its own disk: the
overlay then holds the system alone, which every release replaces), and the
`.clean` and `.before-restore` copies, which are as large as their disks
and new after every clean shutdown. The home disk, and an installed disk,
are backed up as before. `RENKU_TM_EXCLUDE=0` leaves everything to Time
Machine (an exclusion already made stays: `tmutil removeexclusion` undoes
it).

## Window size

Resizing the QEMU window resizes RenkuOS's screen to match, a second after
the window stops changing (`0050`); full screen stays at the panel's own
resolution. The UI scale setting in Screen applies to it.

Another display changes it too: the window moved to another monitor, or
full screen landing on another one (a monitor plugged in or out, the lid
closed), gives RenkuOS that display's size -- in full screen its own
resolution -- and, when the UI scale is Automatic (Screen's choice, or none
made), the scale that display's pixel density calls for (`0068`): the fonts
change, and Tracker and Deskbar restart to show them; applications already
open keep theirs until they start again. Resizing a window changes no
density, and so no scale. `RENKU_RES` keeps full screen at that size.

## Light and dark

RenkuOS has a dark appearance (from air/OS: `0090`), and in a window it
turns light or dark with the Mac (`0094`), at start and whenever the Mac
switches. Screen's "Dark mode" check box, or `screenmode --dark-mode on`
or `off` in Terminal, switches it by hand; `RENKU_FOLLOW_MAC_APPEARANCE=0`
leaves it there.

## Trackpad scrolling

Two-finger scrolling on a Mac trackpad scrolls RenkuOS smoothly, by as
little as the fingers moved (`0060`), where QEMU alone turns every scroll
event into a whole three-line step. A mouse wheel scrolls as before.
`RENKU_SCROLL_POINTS` is how many points of trackpad movement make one
step (40), `RENKU_SCROLL=0` turns it off.

The trackpad's gestures reach it too (`0069`): a pinch zooms the window in
front (Command + and -, as WebPositive, ShowImage and Terminal take it), a
smart zoom (two fingers tapped twice) resets it (Command-0), and a swipe
between pages goes to the next or the previous workspace -- three fingers,
where System Settings > Trackpad leaves that swipe to applications (with
"Swipe between full-screen applications" on four fingers).

## Memory and power

The screen is sent to QEMU only where it changed (`0063`), not whole 50
times a second as before -- at 2560x1664 that was 850 MB a second for a
desktop where nothing moved; an idle desktop now sends a few small
rectangles a second. Programs that
draw to the screen themselves (games, `BDirectWindow`) still get the whole
screen sent while they run.

Memory RenkuOS no longer uses goes back to the Mac (`0061`): QEMU otherwise
holds on to everything the guest ever touched, so a guest that once used 3
GB kept 3 GB of the Mac's memory until it shut down. Free memory is handed
back in the background, a few seconds after a program frees it; Activity
Monitor shows QEMU's memory go down. `RENKU_BALLOON=0` leaves it out.

When the Mac itself runs short of memory (macOS's memory pressure at
warning or critical), the launcher also takes what RenkuOS can spare --
its file cache too, down to 1 GB left to it (512 MB when critical), as its
balloon statistics tell (`0073`) -- and gives it back, 512 MB every 30
seconds, once the Mac has had memory for a minute. `RENKU_MEMORY_RETURN=0`
turns that off.

## Speed

RenkuOS gets as many processors as the Mac has performance cores, at most 8
(it was 4); `RENKU_SMP` sets the number. Its disk is a virtio disk with its
own I/O thread in QEMU (it was a USB stick: reading the disk in large blocks is some 30 times
faster, in 4 KiB blocks twice, five times with four readers), with up to 64
requests at a time (`0121`);
`RENKU_BOOT_BUS=usb` puts it back on USB. Devices interrupt through MSIs,
spread over the processors (`0122`), and app_server scales pictures with
NEON (`0123`). Virtio devices now hear which features the driver took
(upstream `795d52a6`, which was `0126` here), so the disk and the network interrupt and are
notified only when needed (`0125`): sending from RenkuOS 43 -> 67 MB/s.
An idle processor polls briefly before it sleeps when its wake-ups come
soon (`0128`), and TCP acknowledges without a detour through a timer
thread (`0129`): downloading from the Mac 58 -> about 180 MB/s, for about
1% more of a Mac core while RenkuOS sits idle. Programs use the ARMv8.1
atomic instructions as the kernel does (`0130`, an atomic add twice as
fast), libroot Arm's optimized string functions (`0132`, two to four times
as fast), app_server NEON for solid fills (`0131`, +25%; alpha fills
have it from upstream now), and making and deleting small files is 14% faster (`0133`).
`profile` works on arm64 (`0127`), which is how those were found.
`tests/perf-bench.sh` measures all of it against a running RenkuOS, and CI
keeps the numbers in its trend (`renku_drawbench`, `0124`, for drawing;
`idle_cpu_pct`, what QEMU takes while RenkuOS is idle).

## Quitting and resuming

With OpenGL on the Mac's GPU (virgl, the default on a Mac with macOS 15:
see [OpenGL on the Mac's GPU](#opengl-on-the-macs-gpu)), closing the QEMU
window, Cmd-Q or Ctrl-C shut RenkuOS down cleanly, and the next start
boots afresh: QEMU cannot save virgl's state. In 2D (`--gpu 2d`, and
wherever virgl cannot be had), closing the QEMU window, Cmd-Q, or Ctrl-C in the terminal running the
launcher saves the session instead of shutting RenkuOS down: its memory
goes to a file next to the disk (a few seconds; its size is about what the
guest uses), and the next start picks up where it was -- open windows,
running programs -- in a second or two instead of a boot. The clock is set
right on resuming. The saved session is used only if nothing it depends on
changed since: the disks, the ISO, QEMU's version and the vCPU count; it is
otherwise thrown away with a message and RenkuOS boots afresh. `--install`,
`--bridged` and virgl never save one; `RENKU_RESUME=0` turns it off, and `--status`
shows whether one is saved.

Deskbar > Shut Down shuts RenkuOS down as before, and leaves no saved
session. With saving off, quitting asks RenkuOS to shut down: it acts on
QEMU's power button (`0049`), and the launcher also asks it through
`renku_webdavd`, with a key only it knows; QEMU quits once the guest has
powered off. Asking a second time quits at once. An image from before this
cannot take either: Ctrl-C then quits QEMU after 20 seconds, and a closed
window stays open -- closing it again is QEMU's own quit, with its
confirmation.


After every clean shutdown the disks the guest booted from -- the overlay or
installed disk, and the home disk -- are kept as `<name>.clean` next to
them: APFS clones, instant and taking space only as they diverge. If the
guest panics or stops booting after QEMU was killed under it, `--restore`
boots those copies (the broken ones are kept as `<name>.before-restore`):

```sh
./run-qemu-renku-arm64.sh --live --restore      # or ./qemu-renkuos.sh --restore
```

`RENKU_SNAPSHOT=0` turns the copies off.

## Updates

While the live image runs, the launcher looks for a new release a minute
after it starts and then every 6 hours, downloads it in the background
(checked against its SHA-256), and says so in a Mac notification. The next
time RenkuOS is shut down from inside (Deskbar > Shut Down), the new ISO
takes the old one's place, and the start after that boots it -- the home
folder and the apps installed with pkgman are kept, as with any new
release. `RENKU_UPDATE=0` turns it off; `--status` shows a downloaded
update.

Each release's files are listed in a `SHA256SUMS` signed with this
project's key (`SHA256SUMS.sig`, ECDSA P-256), and the launcher and
`qemu-renkuos.sh` take an image only as that list gives it
(`tools/release-sums.sh`, with nothing but the Mac's own `openssl`): a
GitHub account or token taken over could replace a release's files, and
the SHA-256 GitHub shows for them, but not sign them. Releases from before
2026.12.16 are not signed, and go by GitHub's SHA-256 as before.

Releases come in two channels. **Stable**, the default, is GitHub's latest
release: a release first comes out as a beta (a prerelease) and becomes
stable after three days with no newer beta. **Beta** takes the newest
release as soon as it is out:

```sh
./qemu-renkuos.sh --channel beta      # or stable; remembered (renkuos --channel beta)
./qemu-renkuos.sh --rollback          # back to the release this one replaced
./qemu-renkuos.sh --rollback 2026.12.15.4
./qemu-renkuos.sh --fetch-only        # get a new release (or the rollback) ready, start nothing
```

`--rollback` fetches only the blocks the older image differs in, and, as
with any new image, the system overlay and a saved session go and the home
folder stays; the release rolled back from is skipped until a newer one is
out. Only a newer release than the one here is ever installed, so a Mac
going back from beta to stable waits for stable to catch up.

Only what changed is downloaded: two builds of the live image share about
nine tenths of their 64 KB blocks, most of them only moved (2026.12.15.1 to
.2: 43 MB to download instead of the 386 MB `.iso.gz`). A release lists its
ISO's blocks in `renku-arm64-live-current.iso.blocks`
(`tools/iso-delta.pl make`); the launcher and `qemu-renkuos.sh` take every
block the image already here has, wherever it is in it, and fetch the rest
with HTTP range requests, checking each block and then the whole image. A
release without the list, or anything going wrong, means the whole `.iso.gz`
as before.

## Reporting a problem

After a guest crash, or a boot that failed at every vCPU count, the launcher
writes a report to `reports/` next to it (for MacRenkuOS, in
`~/Library/Application Support/Renku/reports`): a .zip with the serial
console log, QEMU's command line, and what the Mac and QEMU are, with the
home folder's path shortened to `~`. It also prints a link -- and, in
Finder, leaves a `.webloc` next to the .zip -- that opens a GitHub issue
with a summary filled in; attach the .zip to it. `--report` writes one for
the last run:

```sh
./run-qemu-renku-arm64.sh --report
```

The serial console logs of the runs before the last are kept too, as
`serial.log.1` (the one before) to `serial.log.5` -- starting RenkuOS again
after a crash no longer overwrites the crash's log -- and a report takes
the last three. `RENKU_SERIAL_KEEP` changes how many are kept.

An application that crashes in RenkuOS is reported too (`0075`): once it is
killed (the crash alert's Kill), its report -- the stack of each of its
threads, the images it had loaded -- is kept in `reports/crashes`, the Mac
shows which application quit, and the next report includes the last five.

## Tests and CI

```sh
tests/webdavd.sh                  # renku_webdavd, built and tested on the Mac (or Linux)
tests/patches-apply.sh            # the patches apply to the pinned RenkuOS/Source commit
tests/progress.sh                 # what a download shows, in a log and in a terminal
tests/boot-smoke.sh some-live.iso # boot headless, check it comes up and shuts down cleanly
tests/desktop-e2e.sh some-live.iso
    # boot twice: the desktop on the screen (QMP screendump), HTTPS, WebPositive,
    # the screen following a new size, a RENKU_FORWARD port, the power button,
    # the home folder kept across a new overlay, an app installed again on it
E2E_WINDOWS=1 tests/window-e2e.sh some-live.iso
    # on a Mac, in QEMU's window: what an idle desktop repaints, a file dropped
    # on a folder window, seamless (each window's picture, a new window, a
    # click moving the focus), full screen across a second display (its
    # window's picture, a click there, the Deskbar on the main one), closing
    # the window (saving the session in 2D, RENKU_GPU=2d; with virgl, the
    # default, shutting down, and where the default goes to 2D)
E2E_WINDOWS=1 xvfb-run -a -s '-screen 0 1920x1080x24' tests/linux-window-e2e.sh some-live.iso
    # on Linux arm64, in QEMU's GTK window: KVM with the host's GIC, the
    # screen's size from xrandr, the clipboard through xclip, a clean copy
    # after SIGTERM and --restore booting it
tests/kvm-lima.sh some-live.iso
    # on a Mac (M3 or later) with limactl: an Ubuntu VM with nested
    # virtualization, and in it boot-smoke and desktop-e2e under KVM (-cpu
    # host, gic-version=host) and --bridged through qemu-bridge-helper;
    # KVM_TCG=1 times a TCG boot next to it; the VM is deleted at the end
tests/cxx-exceptions.sh /root/renku-arm64-work out/cxx-exceptions
    # after a build: a C++ program the cross-compiler links as R SMB and
    # tools/fetch-devel-sdk.sh users do; fails if it has an unwinder of its own;
    # E2E_CXX_BIN=out/cxx-exceptions tests/desktop-e2e.sh runs it in the guest
```

The cross-compiler is built `--disable-shared`, so its `libgcc.a` used to
carry the unwinder and its driver linked plain `-lgcc`: every C++ program it
linked got a hidden copy of the unwinder, registered its frames there, and
aborted on its first throw, because libstdc++ unwinds with
`libgcc_s.so.1`'s. `build-renku-arm64-iso.sh` now makes it link like the gcc
on RenkuOS does -- the unwinder in `libgcc_eh.a`, `-lgcc_s -lgcc` -- on every
build, cached toolchain or not. A program linked before that has to be
linked again (or with `-lgcc_s` before `-lgcc`).

The desktop and window tests log in over SSH with a key of their own, put
in through the share. A new overlay makes sshd's host keys first, which
under TCG takes from seconds to minutes, and sshd waits for its privilege
separation user, which package_daemon adds late in the first boot; so they
put the key until the share takes it, then wait for sshd's banner and a
login within `SSH_TIMEOUT` seconds (default 300); when they never come they
say whether sshd answered at all, with ssh's last error and what the share
holds in `config/settings/ssh` (`tests/ssh-login.sh`, which both source).

GitHub Actions runs all of them on every push (`.github/workflows/ci.yml`;
the boot tests on an arm64 runner, against the latest release's live ISO),
and builds both ISOs and runs the boot tests on the new live one when run
by hand (`.github/workflows/build.yml`, Actions > Build ISO; the window test
on a macOS runner, the Linux host's on an arm64 Linux runner).

A failed check in `tests/desktop-e2e.sh` leaves what the guest was doing
then next to the logs -- its syslog, its processes, the launcher's last
lines (`fail-<n>.txt`) and its screen (`fail-<n>.ppm`) -- which Build ISO
keeps as an artifact. `tools/ci-flaky.py` counts which checks failed over
the last Build ISO runs, reruns included, and how many failures went away
by themselves on a rerun; the daily Build dependencies workflow puts that in
its summary.

Build ISO also follows three numbers from the desktop test (`metrics.json`):
the seconds from the launcher's start to the first SSH login and to Tracker
and Deskbar running, and the memory the guest uses with the desktop up. It
fails when one is clearly worse than the median of the last seven builds of
main (`tools/trend.py`: a quarter slower plus 10 s, a tenth more memory plus
32 MB) and shows them in its summary; a change known to cost that is built
again with `trend_accept`. It compares the desktop, light and dark, with how
it looked (`tests/baselines/`, `tests/screen-compare.py`; rectangles that
change by themselves, such as the clock, in `<name>.mask.json`): a change
fails with the new screen and the difference in red next to the logs, and a
UI change that is meant goes in with its new screenshot copied into
`tests/baselines/`. And it takes the network interface down and up three
times while data comes in from the Mac and goes out to the net, after which
the guest must still answer (upstream `46e1e1ff09`, which was `0110` here).

A guest that stops answering is looked into by the test itself: QEMU's
vCPU registers, five times (`fail-<n>-cpus.txt`), then the kernel debugger
over the serial port (`tests/kdl-dump.py`, `fail-<n>-kdl.log`: the threads,
who holds the locks the others wait for, and their stacks). Build ISO's
`soak_runs` boots the live ISOs of earlier runs `soak_count` times each
through the desktop test, to measure how often that happens.

Releases are made by `.github/workflows/release.yml` (Actions > Release),
from a Build ISO run on main whose build and tests all passed: both ISOs,
the `.gz` and the block list, SHA-256, notes from the commits since the last
release, as a beta unless stable is picked. It then updates the release
before into the new one through the published files, as the launcher does,
and takes the release down again if that does not come out byte for byte.
It signs `SHA256SUMS` with the key in the `RELEASE_SIGNING_KEY` secret (a
second, backup key is kept off GitHub; `tools/release-sums.sh` takes
either) and takes the release down too if the published list does not
check out. Every day it makes the newest beta stable once it has been out
three days -- and only once its live ISO has then passed the whole desktop
test 20 times side by side (`.github/workflows/soak.yml`); a beta that
fails one boot stays a beta, and the next day it is tried again. A beta
promoted by hand (promote=<tag>) goes through the same soak.

The tests try a connection that failed (ssh's own error, as on a runner
short of CPU) again, twice, rather than failing a check on it, as some of
what `tools/ci-flaky.py` counted as going away on a rerun did.

The build downloads packages it does not build -- HaikuPorts' bootstrap
packages, RenkuPorts' WebKit, R Chromium -- from servers that keep only what
they publish now (R Chromium's revisions are replaced within hours). Build
ISO keeps a copy of each in this repository's `build-deps` prerelease, which
the build falls back to, and a daily workflow (`.github/workflows/deps.yml`,
`tools/build-deps.py`) fails if one is gone from its server with no copy.

The build applies `arm64-patch/patches` to one pinned RenkuOS/Source commit,
and upstream takes over some of what they do as it moves on. Every day the
Patches upstream workflow (`.github/workflows/patches-upstream.yml`,
`tools/patch-upstream.py`) applies them, in order, to upstream's current main
instead and reports, in the run's summary, each patch that main already has
(it reverse-applies, or every hunk of it does), has part of, or no longer
takes, and the state of each pull request `arm64-patch/upstream-prs.tsv`
lists. It fails only for something to do now -- a patch wholly upstream or a
listed PR merged: retire it -- not for patches that conflict with main, which
matter only when the pin moves. `tools/patch-upstream.py [--ref <ref>]` runs
the same check here.

This port's own packages (R AppMarket, the image translators, the Korean
input method, R Chromium) are published in RENKU Apps. One whose pinned
version is still published there goes on the image as the file RENKU Apps
publishes, checked against its signed `SHA256SUMS` (`0071`,
`tools/pkgman-packages.sh`); only a version it no longer publishes comes
from `arm64-patch/packages`, where it is kept as it was published. The build's last step checks every package
on the ISO that the signed list names, and fails if one differs
(`RENKU_ALLOW_PACKAGE_MISMATCH=1` lets it finish anyway). The same check
runs on any ISO:

```sh
tools/pkgman-packages.sh check-iso renku-arm64-live.iso   # on the Mac, in the haiku-builder container
```

When RENKU Apps publishes a newer version of one of them, the daily RENKU
Apps pins workflow (`.github/workflows/pins.yml`, `tools/renku-pins.sh`)
moves the pin on a branch of its own (`pins/<name>-<version>`) -- the
published file, checked, and every mention of the version -- and runs Build
ISO on it; it is merged by hand once that passes. `tools/renku-pins.sh check`
lists what is behind.

## SSH

`sshd` starts at boot. The script already forwards a host port to it:

```sh
ssh -p 2222 baron@127.0.0.1
```

works with a key in `~/config/settings/ssh/authorized_keys` (Haiku's
`~/.ssh` equivalent). Password login does not work -- see
[`arm64-patch/README.md`](arm64-patch/README.md) for why.

## More ports

`RENKU_FORWARD` forwards more ports from the Mac (127.0.0.1 only) to the
guest, for a web server or a development server running in RenkuOS:

```sh
RENKU_FORWARD=8080:80 ./qemu-renkuos.sh        # http://127.0.0.1:8080 -> the guest's port 80
RENKU_FORWARD="8080:80,3000,udp:5353:53" ./run-qemu-renku-arm64.sh --live
```

Each is `[tcp|udp:]<Mac port>:<guest port>`; one number forwards that port to
the same one.

## Network shares

Tracker's preferences have a "Network shares" page (arm64-patch 0088, air/OS's
smbfs): server, share, user and password, and whether to mount it when
RenkuOS starts; the Mount menu lists the shares not mounted. Any SMB2 or SMB3
server works -- a Mac's own File Sharing (System Settings > General > Sharing)
is 10.0.2.2 from inside RenkuOS. From a Terminal:

```sh
mkdir /tmp/share
mount -t userlandfs -p "smbfs server=10.0.2.2 share=Public user=me password=..." /tmp/share
```

CI mounts a Samba share this way and reads, writes, moves and removes files
on it (`tests/vm-agent.sh`).

## In UTM

Each release also has `RenkuOS-UTM.zip`: the live medium as a
[UTM](https://mac.getutm.app) virtual machine (`tools/utm-bundle.py`).
Unzip it and open `RenkuOS.utm`. RenkuOS's `vm_agent` (air/OS's, arm64-patch
0083-0086) speaks SPICE's agent protocol, so in UTM, or any SPICE client:

- the clipboard works both ways: text, pictures, files;
- the screen follows the window's size;
- files dropped on the window land on the Desktop;
- UTM's shared directory (Sharing > SPICE WebDAV) is `/Mac`, as the
  launcher's own share is.

What the launcher does beyond that (seamless windows, the Mac's menu bar,
printing, notifications, updates) is the launcher's, not UTM's. The bundle
is built and checked against UTM's own configuration keys, but has not been
opened in UTM by the tests; the agent and the shared folder are tested in CI
(`tests/vm-agent.sh`, with a SPICE stand-in on QEMU's virtio-serial ports:
`RENKU_AGENT_SOCKETS=<dir> ./run-qemu-renku-arm64.sh --live`).

Each release also has `manifest.json`: the commit and Build ISO run it came
from, RenkuOS/Source's commit, the patch set, and every file's size and
SHA-256 (itself in the signed `SHA256SUMS`).

## Known limitations

WebPositive does not play HTML5 audio or video (YouTube says it can't play
the video). This is a HaikuWebKit defect, not something fixed here.

## License

This repository's own work (scripts, patches, docs) is MIT -- see
[`LICENSE`](LICENSE). RenkuOS itself follows its own license, not this one.
