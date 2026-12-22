#!/bin/bash
#
# Boot RenkuOS arm64 in QEMU, on Apple Silicon (hvf) or under emulation.
#
# Usage:
#   ./run-qemu-renku-arm64.sh                boot the installed disk, full screen
#   ./run-qemu-renku-arm64.sh --install      boot the ISO with the disk attached,
#                                       to partition and install with it
#   ./run-qemu-renku-arm64.sh --live          boot renku-arm64-live.iso alone, no
#                                       separate disk at all -- that medium has
#                                       no Installer on it (see arm64-patch's
#                                       0042/0043), only R Chromium already
#                                       included; what MacRenkuOS runs. Writes
#                                       land in a qcow2 overlay next to the ISO
#                                       that persists across runs (delete it to
#                                       reset to a pristine live session);
#                                       the home folder is on a disk of its
#                                       own (see "Home folder" below)
#   ./run-qemu-renku-arm64.sh --headless     no window; QMP control socket only
#   ./run-qemu-renku-arm64.sh --tcg          force emulation over hvf
#   ./run-qemu-renku-arm64.sh --bridged      add a second NIC on the real LAN
#                                       (see "Bridged networking" below)
#   ./run-qemu-renku-arm64.sh --window       start in a window instead of full
#                                       screen (Cmd-F toggles either way);
#                                       --fullscreen is accepted, the default
#   ./run-qemu-renku-arm64.sh --seamless     each of RenkuOS's windows a window
#                                       of the Mac's (see "Seamless" below)
#   ./run-qemu-renku-arm64.sh --mac-apps     shortcuts on the Mac to RenkuOS's apps
#                                       (see "Mac shortcuts" below)
#   ./run-qemu-renku-arm64.sh --open=SIG     open an application in RenkuOS (starting it)
#   ./run-qemu-renku-arm64.sh --gpu=2d       no OpenGL on the Mac's GPU, and quitting
#                                       saves the session again (--gpu=virgl,
#                                       --gpu=auto: see "OpenGL in the guest")
#   ./run-qemu-renku-arm64.sh --clean        remove leftovers and old reports
#   ./run-qemu-renku-arm64.sh --restore      put back the copy of the disk taken
#                                       after the last clean shutdown, then
#                                       boot (see "Clean copies" below)
#   ./run-qemu-renku-arm64.sh --report       make a report of the last run for
#                                       a bug report, without booting (see
#                                       "Reports" below)
#   ./run-qemu-renku-arm64.sh --status       the release, the disks, the clean
#                                       copies, whether QEMU runs; starts
#                                       nothing (with --live: the live disks)
#   RENKU_USB=list ./run-qemu-renku-arm64.sh  the Mac's USB devices, for
#                                       RENKU_USB (see "RENKU_USB" below)
#
# The disk (renku-arm64-vm.img, created empty on first run) persists between
# runs. The installer medium is renku-arm64.iso, built by
# build-renku-arm64-iso.sh.
#
# Settings this port needs -- not preferences, each one earned by someone
# hitting the failure:
#   - Disks must be attached over USB. QEMU's edk2-aarch64 firmware has no
#     SATA driver, so an AHCI disk is invisible to it and the machine drops
#     to the UEFI Shell with "map: No mapping found".
#   - The installer medium and the target disk need SEPARATE xhci
#     controllers. Four devices on one controller makes the guest's xhci
#     driver fail to address the keyboard and tablet ("unable to set
#     address: I/O error"), and input stops working entirely.
#   - Do not mark the installer medium readonly: the live system writes to
#     its own boot volume.
#   - A guest built with arm64-patch 0005 reads the PL031 clock; without it
#     the guest starts at 1970 and every TLS certificate fails. Shutting
#     down from inside the guest (Deskbar > Shut Down, or `shutdown`) ends
#     QEMU by itself through PSCI, which RenkuOS/Source has had since
#     024aeb68a7; an older tree stops at "safe to turn off" instead.
#   - RENKU_AUDIO=none swaps the CoreAudio backend for silence. Whatever
#     it says is QEMU's -audiodev as it is (",id=snd0" is added), options
#     included: RENKU_AUDIO=coreaudio,out.buffer-count=8 for instance.
#     The defaults are kept on purpose: sound that stutters many times a
#     second is the guest running HDA at 96 kHz, which QEMU's 8 KB HDA
#     buffer does not keep up with (arm64-patch 0120 makes it 48 kHz), and
#     no CoreAudio buffer or timer setting helped there (measured into a
#     wav with QEMU's wavcapture: out.buffer-count=8, timer-period=5000
#     and 128-frame buffers were no better than the defaults).
#   - The HDA codec defaults to output-only (hda-output): the duplex codec
#     (hda-duplex, line-out + line-in) makes CoreAudio open the input side
#     too, which fails outright with "Can not open `adc' (no host audio
#     driver)" when the process running this (Terminal, or whatever ran
#     the curl|bash one-liner) has no microphone permission in macOS
#     System Settings -- not something most people running this have
#     granted. So the guest gets a microphone (hda-duplex) only when that
#     permission is already granted, which tools/qemu-notch/mic-status
#     reads without asking. RENKU_MIC=1 asks for it: macOS shows its
#     dialog for the Terminal once, this launch goes on without it, and the
#     next one has it once allowed.
#     RENKU_MIC=0 never gives the guest one. With a backend that is not
#     CoreAudio (none, or wav: RENKU_AUDIO=wav,path=/tmp/out.wav records what
#     the guest plays), RENKU_MIC=1 gives the guest an input without asking
#     macOS anything; none and wav feed it silence.
#   - RENKU_AUDIO_DEVICE=virtio gives the guest a virtio-sound device
#     (virtio-sound-pci, arm64-patch 0070's virtio_sound driver) instead of the
#     emulated Intel HDA: an output stream, and an input stream whenever HDA
#     would have been hda-duplex. HDA stays the default.
#
# Camera (arm64-patch 0111):
#   QEMU cannot hand the guest a Mac's built-in camera (it is no USB device
#   QEMU could claim), so RenkuOS's "Mac Camera" video input connects to
#   10.0.2.100:2287, and QEMU starts tools/qemu-notch/camera for each such
#   connection (guestfwd): it captures with AVFoundation while the guest
#   stays connected -- that is, while an app in RenkuOS (CodyCam) shows the
#   camera -- and the camera is off otherwise. As with the microphone, the
#   guest gets the camera only when macOS already lets the Terminal (or
#   whatever runs this) use it, which `camera --status` reads without
#   asking. RENKU_CAMERA=1 asks: macOS shows its dialog once, and this
#   launch has the camera once it is allowed. RENKU_CAMERA=0 never gives the
#   guest one. RENKU_CAMERA=test gives it tools/camera-test.pl instead,
#   colour bars and no camera at all (for tests; on Linux too).
#
# Bridged networking (--bridged):
#   The default NIC is QEMU usermode NAT (hostfwd tcp:127.0.0.1:2222-:22) --
#   the guest is only reachable from this Mac, never from other machines on
#   the LAN. (The forward used to listen on every interface, which put the
#   guest's sshd on the LAN after all; it is bound to loopback now.)
#   RENKU_FORWARD forwards more ports the same way, e.g. RENKU_FORWARD=8080:80
#   to open a web server in the guest at http://127.0.0.1:8080 on the Mac
#   ("8080:80,3000", "udp:5353:53": tcp unless it says udp; one number
#   forwards that port to the same one).
#   --bridged adds a SECOND NIC on vmnet-bridged, which puts the guest
#   directly on the real network with its own DHCP-assigned IP, reachable
#   from any machine on the LAN (sshd already runs at boot -- see AGENTS.md).
#   It is additive, not a replacement: the first NIC and port 2222 keep
#   working exactly as before.
#
#   vmnet-bridged needs the com.apple.vm.networking entitlement to run
#   unprivileged, which Apple does not hand out to ordinary signed/unsigned
#   binaries (Homebrew's qemu doesn't have it) -- confirmed against QEMU's
#   own issue tracker and Apple's developer forums, not guessed. Without it,
#   vmnet-bridged needs root. --bridged re-execs this script's qemu call
#   through sudo for that reason; it is not needed and not used without the
#   flag. The bridge interface is auto-detected from the default route
#   (`route -n get default`); override with RENKU_NET_IFACE=en1 etc. if that
#   picks the wrong one.
#
#   The guest's bridged IP is DHCP-assigned and not predictable from the
#   host side -- check it in the guest's own Network preferences after boot.
#
# OpenGL in the guest (RENKU_GPU, --gpu=auto|virgl|2d; docs/virgl-plan.md):
#   virgl gives the guest a second GPU, virtio-gpu-gl-pci, whose 3D
#   commands virglrenderer replays on the Mac's GPU (ANGLE over Metal);
#   QEMU's window shows the first one, the usual 2D virtio-gpu-pci, with
#   -display cocoa,gl=es (RENKU_GPU_GL=core: OpenGL.framework instead).
#   auto, the default: virgl on a Mac with QEMU's window, 2D with
#   --headless, --install, --bridged, on Linux, and with a RENKU_QEMU_DIR
#   of one's own (that QEMU in 2D). 2d: never virgl.
#   Homebrew's QEMU cannot do virgl: it takes a QEMU built by
#   tools/qemu-virgl/build.sh, unpacked at RENKU_QEMU_DIR, whose bin/
#   goes first on PATH for the whole run and whose firmware is used.
#   Without RENKU_QEMU_DIR, the one a release publishes
#   (qemu-virgl-macos-arm64.tar.gz) is fetched into ./qemu-virgl
#   (RENKU_VIRGL_CACHE moves it) by tools/qemu-virgl/fetch.sh -- that of
#   the live image's release (renku-arm64-live.tag; RENKU_VIRGL_RELEASE
#   names another), else the latest -- and taken only as the release's
#   signed SHA256SUMS gives it; again only when the release's changes. A
#   ./qemu-virgl of one's own (build.sh's, unpacked) is used as it is.
#   Where none can be had (offline with none here, an older release, a Mac
#   before macOS 15) the run goes on in 2D. A guest without virgl support
#   uses the same device in 2D. On Linux, RENKU_GPU=virgl takes the
#   distribution's QEMU (gl=on in its window; egl-headless with a render
#   node without one).
#   When virgl does not get RenkuOS to its desktop, the launcher starts it
#   again, once, in 2D, saying why in one line: QEMU quits before the guest
#   boots (its OpenGL display or virglrenderer), the boot hangs (the boot
#   watchdog), or renku_windows (seamless's port) lists no window within
#   RENKU_GPU_DESKTOP_WAIT seconds (240, four times that under TCG) -- the
#   guest is then shut down first.
#   A virgl session is never saved on quitting (QEMU cannot migrate virgl
#   state): closing the window shuts the guest down, and the next start
#   boots afresh; RENKU_GPU=2d keeps quitting and resuming. A session saved
#   in 2D before is picked up in 2D, once (auto): quitting that run shuts
#   RenkuOS down, and the next start is virgl's. With an explicit
#   RENKU_GPU=virgl it is not used.
#
# Full screen and the notch:
#   macOS keeps a native full-screen window below a MacBook's camera notch,
#   which left a black strip across the top of the guest. The cocoa display
#   is therefore run with tools/qemu-notch/libqemu-notch.dylib injected
#   (built on first use). Full screen stays macOS's own (a Space of its own,
#   Cmd-Tab works); the dylib moves QEMU's view into a window over the whole
#   screen inside that Space, the strip beside the notch included. The guest
#   is offered the Mac's main display resolution (2560x1664 on a 13" MacBook
#   Air) and its real size, and R Retina picks the UI scale from that;
#   RENKU_RES=WxH overrides the resolution, RENKU_GUEST_SCALE multiplies it,
#   RENKU_NOTCH=0 leaves QEMU's own full screen alone. Full screen on another
#   display (a monitor plugged in or out, the lid closed) proposes that
#   display's own resolution and size, and RenkuOS's UI scale follows its
#   pixel density (renku_resize, arm64-patch 0068) -- unless RENKU_RES is set.
#   With more than one display, full screen spans them all (as seamless mode
#   does): RenkuOS's screen is their union, the full-screen display shows
#   its part through QEMU's view and every other one through a window of the
#   dylib's; centered windows, alerts and the Deskbar go to the main
#   display's part (arm64-patch 0112). A display plugged in or out spans
#   again, or goes back to one. RENKU_DISPLAYS=1 keeps full screen on one
#   display; it needs seamless's channel (not with RENKU_SEAMLESS=0).
#
# Seamless (--seamless, or View > Seamless / Control-Command-S any time):
#   each of RenkuOS's windows -- its yellow tab and border included, nothing
#   of the Mac's around it -- a window of its own among the Mac's, RenkuOS's
#   desktop gone. renku_windows in the guest (arm64-patch 0067, port 2286,
#   forwarded from a port of 127.0.0.1 picked here) says where its windows
#   are; the dylib cuts each out of QEMU's picture of the screen and passes
#   clicks and keys back through a QMP monitor of its own ($RUN_DIR/
#   seamless.qmp). RenkuOS's screen is the Mac's, below the menu bar and
#   beside the Dock, a pixel for a pixel. Starts in a window (not full
#   screen) and turns seamless once RenkuOS's desktop is up.
#   RENKU_SEAMLESS=0 leaves it out altogether.
#   The Mac's menu bar shows the menus of the RenkuOS window in front (0080);
#   RENKU_SEAMLESS_MENUS=0 keeps QEMU's own. With several displays RenkuOS's
#   screen spans them all, at the sharpest one's scale.
#
# Clipboard (on by default, arm64-patch 0065):
#   RenkuOS's clipboard and the Mac's are one: text, styled text (RTF both
#   ways) and images (PNG). QEMU's cocoa display has no clipboard support at
#   all, and Haiku no virtio-console; so renku_clipboard in the guest listens
#   on port 2285, forwarded from a port of 127.0.0.1 picked here, and the
#   dylib -- in QEMU, so it can use NSPasteboard, which tells nobody about a
#   change: it looks at its change count twice a second -- sends each side's
#   changes to the other. Files too (0079): what the Finder copies can be
#   pasted in Tracker, and the other way, as one tar archive of them (at
#   most 256 MB); RenkuOS's come to ~/Library/Caches/RenkuOS/Clipboard
#   (the last copy only). RENKU_CLIPBOARD=0 turns it off; for a test,
#   RENKU_CLIPBOARD_PASTEBOARD is a named pasteboard to use instead of the
#   Mac's own, RENKU_CLIPBOARD_DIR another folder for files. (--clipboard, which used to turn on a sync over SSH, is
#   accepted and changes nothing.)
#
# Keyboard (with the clipboard, arm64-patch 0072):
#   RenkuOS's keymap follows the Mac's input source -- a French, German or
#   Dvorak layout picks RenkuOS's own (its Mac variant where it has one) --
#   and the Mac's Korean input turns RenkuOS's Korean input method (RENKU
#   Apps' koreanime) on, 2-beolsik or 3-beolsik as on the Mac; another input
#   source turns its Korean mode off. Told when the input source changes and
#   whenever RenkuOS starts, so a keymap picked inside RenkuOS lasts until
#   then. RENKU_INPUT_SOURCE=0 leaves RenkuOS's keyboard alone.
#
# Memory back to the Mac when it runs short (arm64-patch 0073):
#   RenkuOS already gives back the memory it does not use (0061). When the
#   Mac is short of memory itself -- macOS's memory pressure at warning or
#   critical; Linux's PSI -- the launcher also takes what RenkuOS can spare
#   (its free and cached memory, as its balloon statistics tell) down to
#   1 GB left to it (512 MB when critical), through the balloon, and gives
#   it back, 512 MB every 30 s, once the Mac has had none for a minute.
#   A balloon size set by anyone else (QMP's balloon) is left alone.
#   RENKU_MEMORY_RETURN=0 turns this off; for a test, RENKU_PRESSURE_FILE
#   holds the level instead (1 normal, 2 warning, 4 critical).
#
# Shared folder (on by default):
#   The guest's home folder (/boot/home) shows up on the Mac as a network
#   volume named RenkuOS (Finder > Locations), read-write, with no login. The
#   guest serves it over WebDAV (renku_webdavd, arm64-patch 0047) on port
#   2280, forwarded to 127.0.0.1:2280 here only -- never the LAN -- and
#   answering only requests addressed to 127.0.0.1/localhost, so a web page
#   that rebinds its own name to 127.0.0.1 can't reach it either; this
#   script mounts it with `mount_webdav -S` once the guest answers, then
#   unmounts it when QEMU exits. Not through Finder's own "Connect to
#   Server" path (`mount volume` / NetFS): that pops a "connect as" login
#   dialog for 127.0.0.1 even though the server asks for no credentials; -S
#   suppresses all UI.
#
#   Every process on the Mac reaches 127.0.0.1:2280, so the share is not at
#   a guessable URL: every run makes a new share key and the share is at
#   http://127.0.0.1:2280/<share key>/RenkuOS/. A key in the path, not a
#   password: mount_webdav takes a password only from the keychain or a
#   dialog, and webdavfs_agent then asks for keychain access in a dialog of
#   its own, over and over. The guest learns this run's keys from a QEMU
#   guestfwd: connecting to 10.0.2.100:2281, which only the guest can
#   reach, runs `cat` on the keys file in this run's private directory.
#   (Other accounts on the same Mac can read the mounted URL in `mount`'s
#   output; the control key below is in no URL.) A guest from before the
#   keys ignores them and serves /RenkuOS/ as before, which this script
#   then mounts instead.
#
#   The other way round, a folder of the Mac is a volume of RenkuOS, /Mac,
#   on its Desktop as "Mac": ~/RenkuOS (made when missing; a folder Finder
#   needs no permission dialog for), or the one RENKU_MAC_FOLDER names,
#   named after itself then; RENKU_MAC_FOLDER=0 offers none. The guest's
#   renku_macfs (arm64-patch 0064, userlandfs) connects to 10.0.2.100:2284,
#   a guestfwd that has QEMU start tools/mac-folder.pl for the connection,
#   confined to that folder; nothing else on the Mac or the LAN reaches it.
#   RENKU_MAC_FOLDER_9P=1 shares the same folder over virtio-9p instead
#   (QEMU's -fsdev local, security_model=none: files are the Mac user's,
#   with the modes they have on the Mac), which the guest's 9p file
#   system (arm64-patch 0119) mounts as /Mac: no perl in between, and
#   faster, but what changes on the Mac side reaches Tracker only when it
#   looks again (9P tells the guest of no change). RENKU_9P_FOLDER=<folder>
#   shares one more folder over virtio-9p, as /<its name> (the bytes
#   [A-Za-z0-9._-] of it, 31 at most: QEMU's limit for a tag). An image
#   without 0119 leaves the virtio-9p devices alone.
#
#   A guest built without 0047 just never answers and nothing is mounted.
#   RENKU_SHARE=0 turns the mount off (the port stays forwarded: it is also
#   how the guest is shut down, below), RENKU_SHARE_PORT moves the host
#   port, RENKU_SHARE_MNT moves the mount point (default
#   ~/Library/Application Support/Renku/RenkuOS; Finder lists the volume by
#   name, not by that path).
#
# Shutting down (closing the window, Cmd-Q, Ctrl-C):
#   QEMU on its own pulls the plug on all three, and a guest that loses
#   power before its write-back cache is flushed can come up with a
#   corrupted boot loader or system package (AGENTS.md, "Shut the guest
#   down properly"). A guest with arm64-patch 0049 acts on QEMU's ACPI power
#   button (system_powerdown) by itself; older ones ignore it. So:
#     - QEMU runs in a process group of its own, so Ctrl-C in this terminal
#       reaches this script and not QEMU;
#     - the notch dylib turns quitting QEMU's window (close button, Cmd-Q)
#       into a QMP system_powerdown, and leaves QEMU running;
#     - Ctrl-C (or SIGTERM/SIGHUP) presses the power button too, and it and
#       every POWERDOWN QEMU reports also ask the guest to shut down: POST
#       /.renku/shutdown to renku_webdavd with this run's control key, which
#       runs /bin/shutdown in the guest. The guest then powers QEMU off
#       itself.
#   Asking a second time (window or Ctrl-C) quits QEMU at once, for a guest
#   that no longer answers. When renku_webdavd does not take the request
#   (an image from before it, or one still booting after 15 s of asking),
#   Ctrl-C gives the power button 20 s more and then quits QEMU, and a
#   window close leaves it running -- closing it again is QEMU's own quit,
#   confirmation and all.
#
# Suspend and resume (in 2D; RENKU_RESUME=0 turns it off):
#   Quitting (window, Cmd-Q, Ctrl-C, SIGTERM) saves the session instead of
#   shutting RenkuOS down: the guest is stopped, its memory and devices
#   written next to the disk it boots from as <name>.vmstate (QEMU's
#   migration to a file, mapped-ram: only memory in use takes space, a few
#   seconds for a few GB), and QEMU quit, which flushes the disks. The next
#   start loads it into a QEMU started with "-incoming defer" and the guest
#   runs on from where it was, its clock set to the Mac's, in a second or
#   two instead of a boot. A saved session is used once and deleted.
#   <name>.vmstate.info says what it belongs to: QEMU's version, the vCPU
#   count, the share and control keys the guest was given (it keeps them,
#   so they are given again), and every disk's size and modification time
#   when QEMU quit. If any differs -- a disk replaced or touched, QEMU
#   upgraded -- or it cannot be loaded, or with --restore, it is deleted
#   and RenkuOS boots as after a power cut (the disks were flushed; a
#   journal replay at most). A save that fails shuts RenkuOS down instead.
#   Shutting down from inside (Deskbar > Shut Down) is a clean shutdown as
#   before, and leaves nothing to resume. Not with --install or --bridged,
#   nor with a virtio-9p folder (RENKU_MAC_FOLDER_9P, RENKU_9P_FOLDER: QEMU
#   migrates no 9P export the guest has mounted), nor with virgl -- the default on a Mac with QEMU's window, see "OpenGL
#   in the guest" above: --gpu=2d (RENKU_GPU=2d) brings it back.
#
# Updates (live sessions of qemu-renkuos.sh or MacRenkuOS; RENKU_UPDATE=0
# turns it off):
#   A minute after it starts and every six hours, the launcher asks GitHub
#   for the latest release; a newer one than renku-arm64-live.tag names is
#   downloaded at low priority as renku-arm64-live.iso.next -- only the
#   blocks that changed, from the ISO already here, where the release lists
#   them (renku-arm64-live-current.iso.blocks, tools/iso-delta.pl) -- checked against
#   the SHA-256 GitHub gives for it, and the Mac shows a notification. When
#   RenkuOS shuts down from inside, it is put in place of the ISO, and the
#   overlay, which belongs to the old one, deleted (the home disk stays). A
#   saved session keeps the old image until then. Which release: the
#   channel's newest (renku-arm64-live.channel next to the ISO, or
#   RENKU_CHANNEL: stable, GitHub's latest release, by default; beta, the
#   newest including prereleases), only if newer than this one, and not the
#   one rolled back from (renku-arm64-live.skip; qemu-renkuos.sh --rollback).
#   For tests: RENKU_UPDATE_API is another URL for the release (or a list of
#   them), RENKU_UPDATE_DELAY the first wait in seconds.
#
# Clean copies (on by default; RENKU_SNAPSHOT=0 turns them off):
#   After the guest shuts down cleanly -- powered off from inside, which
#   QMP reports as a guest SHUTDOWN -- the disk it booted from (the live
#   overlay, or renku-arm64-vm.img) is copied next to it as <name>.clean.
#   The copy is an APFS clone (cp -c; a reflink on Linux): instant, and it
#   only takes space as the two diverge. On a filesystem without clones no
#   copy is made. The live home disk (below) gets one too. --restore moves
#   each disk that has a clean copy aside as <name>.before-restore and
#   boots the clean copies instead -- for a guest that panics or no longer
#   boots after QEMU was killed under it.
#
# Home folder (--live; RENKU_HOME_VOLUME=0 turns it off):
#   The live overlay belongs to one ISO -- qemu-renkuos.sh deletes it when
#   it downloads a new release -- so the home folder is kept on a disk of its
#   own, renku-arm64-live-home.qcow2 next to the overlay (RENKU_HOME_DISK
#   moves it), which a new ISO leaves alone. It is attached as a modern-only
#   virtio-blk disk: a second USB disk with a file system on it hangs the
#   boot, and a legacy virtio device shares port 0 with
#   virtio-net in a guest from before arm64-patch 0051.
#   It is created empty, RENKU_HOME_SIZE (64G) at most and growing as it is
#   written, with a marker the guest looks for: a guest with arm64-patch
#   0048 makes a "RenkuOS Home" volume of it on the first boot, copies the
#   image's home folder there, and mounts it on /boot/home from then on.
#   What a newer image adds to its home folder is copied over too. An older
#   guest ignores the disk. Deleting it starts the home folder afresh.
#   A guest with arm64-patch 0054 discards the volume's free space at every
#   boot, and QEMU (discard=unmap) gives that space back to the Mac.
#
# Sleep:
#   The guest's clock stands still while the Mac sleeps or QEMU is stopped,
#   and the guest reads QEMU's RTC only at boot. A loop here notices a
#   sleep (15 s that took much longer) and QMP's RESUME after a STOP, and
#   sets the guest's clock to the Mac's through renku_webdavd (0047's
#   POST /.renku/time, with the control key). After a sleep it also
#   remounts the share if the mount stopped answering while the guest
#   still does.
#
# Time Machine (RENKU_TM_EXCLUDE=0 turns it off):
#   The ISO, the live overlay when the home disk is in use, and the .clean
#   and .before-restore copies are excluded from Time Machine (tmutil
#   addexclusion): all of it can be made again, and the copies are new
#   after every clean shutdown. The home disk and an installed disk are not.
#
# Languages and time zone (arm64-patch 0074; RENKU_MAC_LOCALE=0 leaves it):
#   The Mac's languages, formats and time zone go to the guest's renku_mac
#   through the share, which takes them where nobody chose yet -- once for
#   a home folder, and a Locale or Time settings file there wins. A Korean
#   Mac starts RenkuOS in Korean, with the Korean input method, in Seoul's
#   time. RENKU_MAC_LOCALE="languages=..;conventions=..;timezone=.." gives
#   them instead.
#
# Mac shortcuts (arm64-patch 0074):
#   --mac-apps makes, in ~/Applications/RenkuOS (RENKU_MAC_APPS_DIR), a
#   shortcut for each of RenkuOS's applications -- "StyledEdit
#   (RenkuOS).app", with its icon -- that Spotlight, Launchpad and the Dock
#   start like the Mac's: it runs the launcher with --seamless
#   --open=<signature> (qemu-renkuos.sh when it started this one), which
#   asks the running RenkuOS to open it, or starts RenkuOS first. The list
#   comes from RenkuOS while it runs (kept in renku-apps/ next to the
#   disk); the shortcuts follow it once made, and delete the folder to
#   remove them.
#
# Crashes (arm64-patch 0075; RENKU_MAC_BRIDGE=0 leaves it):
#   An application that crashes in RenkuOS and is killed leaves debug_server's
#   report (its threads' stacks, the images loaded) in reports/crashes; the
#   Mac shows which one quit, and --report includes the last five.
#
# Disk space:
#   A guest with arm64-patch 0076 takes discards on the system volume
#   too: `fstrim /boot` in RenkuOS gives back what was installed and
#   removed (the home folder's is trimmed at every boot, 0054). --status says what the files here take and what --clean
#   would free; --clean (with RenkuOS shut down) removes what an interrupted
#   download or copy left, the copies --restore set aside, and reports,
#   crash reports and serial logs over RENKU_CLEAN_DAYS (30) days old --
#   never a disk, its clean copy, a saved session or a downloaded update.
#
# Signed releases:
#   A release's images are taken only as its SHA256SUMS, signed with this
#   project's key, gives them (tools/release-sums.sh); one from before
#   releases were signed, by the SHA-256 GitHub gives.
#
# Reports (--report, and after a crash or a failed boot):
#   A .zip in reports/ next to this script (RENKU_REPORT_DIR moves it) with
#   the serial console log, QEMU's command line, and what this Mac and QEMU
#   are -- the home folder's path is shortened to ~, and no keys are in it --
#   plus a link that opens a GitHub issue with a summary filled in: attach
#   the .zip to it. Written after a guest kernel panic and after a boot that
#   failed at every vCPU count; --report writes one for the last run.
#   The serial logs of the runs before are kept as serial.log.1 to .5
#   (RENKU_SERIAL_KEEP changes how many; a report takes the last three too),
#   so starting RenkuOS again after a crash no longer loses its log.
#
# For tests and CI: RENKU_SHARE_KEY sets the share key instead of a random
# one (16 or more letters and digits); RENKU_VNC=127.0.0.1:N adds a VNC
# display to --headless (QEMU's VNC server passes a client's desktop size to
# the guest, as resizing the window does); RENKU_SHUTDOWN_REQUEST=0 leaves
# shutting down to the power button alone.
#
# Linux (an arm64 host: a Raspberry Pi 5, an Ampere or Graviton machine;
# tests/linux-window-e2e.sh, and CI's boot-smoke; KVM itself through
# tests/kvm-lima.sh, nested in a Mac's Lima VM):
#   KVM when /dev/kvm is usable (-cpu host, gic-version=host: GICv2 on a
#   Pi 5's GIC-400, GICv3 on a server), else TCG, and it says why. QEMU's
#   GTK window (SDL when QEMU has no GTK), full screen unless --window
#   (Ctrl-Alt-F toggles), the guest at the screen's size (xrandr, else the
#   connected panel in /sys/class/drm, else 1920x1080). Its close button is
#   off -- closing it would pull the power: shut RenkuOS down from its
#   Deskbar, or press Ctrl-C here. Without a desktop (DISPLAY or
#   WAYLAND_DISPLAY), as over SSH, or with --headless: no window
#   (RENKU_VNC=127.0.0.1:1 gives one over VNC). Firmware from the distro's
#   package (qemu-efi-aarch64 / AAVMF, edk2-aarch64); what to install is
#   printed when something is missing, never installed here. Memory: half of
#   the host's, at most 8 GB (RENKU_MEM). Sound through PipeWire,
#   PulseAudio or ALSA with a window, none without. The clipboard (0065)
#   through tools/linux-clipboard.py with wl-clipboard or xclip, text and
#   pictures. --restore's clean copies are reflinks where the filesystem
#   has them (Btrfs, XFS), full copies elsewhere (ext4). --bridged uses
#   QEMU's bridge helper on RENKU_NET_BRIDGE (br0; allowed in
#   /etc/qemu/bridge.conf), no sudo -- the helper setuid or with
#   cap_net_admin (Debian and Ubuntu ship it with neither: sudo setcap
#   cap_net_admin+ep once), all three checked before QEMU starts, as QEMU
#   itself says only "bridge helper failed". What needs the Mac's dylib -- the
#   notch's full screen, seamless, dropping files on the window,
#   smooth scrolling, the Mac's share mount and camera -- is off, with a
#   line saying so; ~/RenkuOS is still /Mac in RenkuOS.
#
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OS="$(uname -s)"

DISK="${RENKU_DISK:-$DIR/renku-arm64-vm.img}"
ISO="${RENKU_ISO:-$DIR/renku-arm64.iso}"
HDA_CODEC="hda-output"

INSTALL=0; LIVE=0; HEADLESS=0; FORCE_TCG=0; BRIDGED=0; FULLSCREEN=1; SEAMLESS=0
RESTORE=0; REPORT=0; STATUS=0; OPEN_APP=""; MAC_APPS=0; CLEAN=0
# (for a start again in 2D: see "OpenGL in the guest" above)
ORIG_ARGS=("$@")
for a in "$@"; do
	case "$a" in
		--gpu=*)     RENKU_GPU="${a#--gpu=}" ;;
		--open=*)    OPEN_APP="${a#--open=}" ;;
		--mac-apps)  MAC_APPS=1 ;;
		--clean)     CLEAN=1 ;;
		--install)   INSTALL=1 ;;
		--live)      LIVE=1 ;;
		--headless)  HEADLESS=1 ;;
		--tcg)       FORCE_TCG=1 ;;
		--bridged)   BRIDGED=1 ;;
		--clipboard) ;;	# (on by default now: RENKU_CLIPBOARD)
		--fullscreen) FULLSCREEN=1 ;;
		--window)    FULLSCREEN=0 ;;
		--seamless)  FULLSCREEN=0; SEAMLESS=1 ;;
		--restore)   RESTORE=1 ;;
		--report)    REPORT=1 ;;
		--status)    STATUS=1 ;;
		*) echo "unknown option: $a" >&2; exit 1 ;;
	esac
done
if [ "$OS" != "Darwin" ]; then
	if [ "$SEAMLESS" = "1" ]; then
		echo "seamless: needs the Mac's dylib -- off on $OS, a plain window instead" >&2
		SEAMLESS=0
	fi
fi

# What to install on this Linux, for a message (never run here: it needs sudo).
linux_install_hint() {
	local id="" like=""
	if [ -r /etc/os-release ]; then
		id="$(. /etc/os-release && echo "${ID:-}")"
		like="$(. /etc/os-release && echo "${ID_LIKE:-}")"
	fi
	case " $id $like " in
		*" debian "*|*" ubuntu "*|*" raspbian "*)
			echo "sudo apt install qemu-system-arm qemu-efi-aarch64 qemu-utils qemu-system-gui netcat-openbsd perl curl" ;;
		*" fedora "*|*" rhel "*|*" centos "*)
			echo "sudo dnf install qemu-system-aarch64 qemu-img edk2-aarch64 qemu-ui-gtk nmap-ncat perl curl" ;;
		*" arch "*|*" archarm "*|*" manjaro "*)
			echo "sudo pacman -S qemu-system-aarch64 qemu-img edk2-aarch64 qemu-ui-gtk openbsd-netcat perl curl" ;;
		*" opensuse"*|*" suse "*)
			echo "sudo zypper install qemu-arm qemu-uefi-aarch64 qemu-tools qemu-ui-gtk netcat-openbsd perl curl" ;;
		*)
			echo "your distribution's qemu-system-aarch64, its edk2/AAVMF aarch64 firmware, qemu-img, netcat (with -U), perl and curl" ;;
	esac
}

# Which GPU, and which QEMU (see "OpenGL in the guest" above)
GPU_MODE="${RENKU_GPU:-auto}"
GPU_GL="${RENKU_GPU_GL:-es}"
case "$GPU_MODE" in auto|2d|virgl) ;; *) echo "RENKU_GPU is auto, virgl or 2d, not $GPU_MODE" >&2; exit 1 ;; esac
case "$GPU_GL" in es|core) ;; *) echo "RENKU_GPU_GL is es or core, not $GPU_GL" >&2; exit 1 ;; esac
# auto: virgl on a Mac with QEMU's window -- not for --install or --bridged,
# nor with a RENKU_QEMU_DIR of one's own (that QEMU in 2D, as before), nor
# for what starts no QEMU. A session saved in 2D is picked up in 2D, once
# (GPU_RESUME_2D; quitting that run shuts RenkuOS down, and the next start
# is virgl's).
GPU_RESUME_2D=0
if [ "$GPU_MODE" = auto ]; then
	GPU_MODE=2d
	if [ "$OS" = Darwin ] && [ "$HEADLESS" = 0 ] && [ "$INSTALL" = 0 ] && [ "$BRIDGED" = 0 ] \
	   && [ -z "${RENKU_QEMU_DIR:-}" ] && [ "$STATUS$REPORT$CLEAN$MAC_APPS" = 0000 ]; then
		GPU_MODE=virgl
		saved="$DISK"
		[ "$LIVE" = 1 ] && saved="$(dirname "$DISK")/renku-arm64-live-overlay.qcow2"
		if [ -f "$saved.vmstate" ] && [ "${RENKU_RESUME:-1}" = 1 ] && [ "$RESTORE" = 0 ]; then
			GPU_MODE=2d
			GPU_RESUME_2D=1
		fi
	fi
fi
QEMU_DIR="${RENKU_QEMU_DIR:-}"
# (the release's own, fetched and checked by tools/qemu-virgl/fetch.sh into
# RENKU_VIRGL_CACHE, default here -- a ./qemu-virgl of one's own is kept as
# it is -- not for what starts no QEMU)
if [ -z "$QEMU_DIR" ] && [ "$GPU_MODE" = virgl ] && [ "$OS" = Darwin ] && [ "$HEADLESS" = 0 ] \
   && [ "$STATUS$REPORT$CLEAN$MAC_APPS" = 0000 ] && [ -f "$DIR/tools/qemu-virgl/fetch.sh" ]; then
	VIRGL_TAG="${RENKU_VIRGL_RELEASE:-$(cat "$DIR/renku-arm64-live.tag" 2>/dev/null || true)}"
	[ -n "$VIRGL_TAG" ] || VIRGL_TAG="$(curl -fsSL --max-time 10 "https://api.github.com/repos/rainygirl/renkuos-arm64/releases/latest" 2>/dev/null \
		| perl -MJSON::PP -0777 -ne 'my $r = eval { JSON::PP->new->decode($_) }; print $r->{tag_name} if $r && $r->{tag_name}' || true)"
	if [ -n "$VIRGL_TAG" ] && QEMU_DIR="$(bash "$DIR/tools/qemu-virgl/fetch.sh" "$VIRGL_TAG" "${RENKU_VIRGL_CACHE:-$DIR}")"; then
		echo "gpu:      QEMU with virgl: $QEMU_DIR ($(cut -d' ' -f1 "$QEMU_DIR/.release" 2>/dev/null || echo 'its own'))"
	else
		echo "gpu:      no QEMU with virgl for this Mac${VIRGL_TAG:+ in RenkuOS $VIRGL_TAG} -- the QEMU on PATH, in 2D" >&2
		QEMU_DIR=""
		GPU_MODE=2d
	fi
fi
[ -z "$QEMU_DIR" ] && [ "$GPU_MODE" = virgl ] && QEMU_DIR="$DIR/qemu-virgl"
if [ -n "$QEMU_DIR" ] && [ ! -x "$QEMU_DIR/bin/qemu-system-aarch64" ]; then
	echo "gpu:      no QEMU at $QEMU_DIR (tools/qemu-virgl/build.sh makes one) -- the QEMU on PATH, in 2D" >&2
	QEMU_DIR=""
	GPU_MODE=2d
fi
if [ -n "$QEMU_DIR" ]; then
	QEMU_DIR="$(cd "$QEMU_DIR" && pwd)"
	PATH="$QEMU_DIR/bin:$PATH"
	export PATH
fi
# Linux: QEMU's own window (GTK, else SDL) on the desktop this runs in; none
# without a desktop or a QEMU with neither (see "Linux" above).
LINUX_UI=""
# (quiet for what only asks a running RenkuOS or this folder something:
# --open, --mac-apps, --status, --report, --clean)
LINUX_UI_SAY=1
[ -z "$OPEN_APP" ] && [ "$MAC_APPS" = "0" ] && [ "$STATUS" = "0" ] && [ "$REPORT" = "0" ] \
	&& [ "$CLEAN" = "0" ] || LINUX_UI_SAY=0
if [ "$OS" != "Darwin" ] && [ "$LINUX_UI_SAY" = "1" ] && ! command -v qemu-system-aarch64 >/dev/null 2>&1; then
	echo "qemu-system-aarch64 not found -- install it: $(linux_install_hint)" >&2
	exit 1
fi
if [ "$OS" != "Darwin" ] && [ "$HEADLESS" = "0" ]; then
	if [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
		[ "$LINUX_UI_SAY" = 0 ] || echo "display:  no desktop here (DISPLAY, WAYLAND_DISPLAY) -- no window (RENKU_VNC=127.0.0.1:1 gives one over VNC)" >&2
		HEADLESS=1
	else
		displays="$(qemu-system-aarch64 -display help 2>/dev/null || true)"
		for LINUX_UI in ${RENKU_LINUX_UI:-gtk sdl}; do
			printf '%s\n' "$displays" | grep -qx "$LINUX_UI" && break
			LINUX_UI=""
		done
		if [ -z "$LINUX_UI" ]; then
			[ "$LINUX_UI_SAY" = 0 ] || echo "display:  this QEMU has no GTK or SDL window ($(linux_install_hint)) -- no window" >&2
			HEADLESS=1
		fi
	fi
fi
# Linux: half of the host's memory, at most the 8 GB a Mac gets (a Pi 5 may
# have 4 GB in all)
if [ "$OS" != "Darwin" ] && [ -z "${RENKU_MEM:-}" ] && [ -r /proc/meminfo ]; then
	host_mb="$(awk '/^MemTotal:/ { print int($2 / 1024); exit }' /proc/meminfo)"
	if [ -n "$host_mb" ] && [ "$host_mb" -lt 16384 ]; then
		RENKU_MEM=$((host_mb / 2))
		[ "$RENKU_MEM" -ge 2048 ] || RENKU_MEM=2048
	fi
fi
RENDER_NODE=""
if [ "$GPU_MODE" = virgl ]; then
	if [ "$OS" = Darwin ] && [ "$HEADLESS" = 1 ]; then
		echo "gpu:      virgl needs QEMU's window on a Mac (no OpenGL display without one) -- 2D" >&2
		GPU_MODE=2d
	elif [ "$OS" != Darwin ] && [ "$HEADLESS" = 1 ]; then
		for RENDER_NODE in /dev/dri/renderD*; do [ -r "$RENDER_NODE" ] && [ -w "$RENDER_NODE" ] && break; RENDER_NODE=""; done
		if [ -z "$RENDER_NODE" ]; then
			echo "gpu:      virgl headless needs a render node (/dev/dri/renderD*) for egl-headless -- 2D" >&2
			GPU_MODE=2d
		fi
	fi
	if [ "$GPU_MODE" = virgl ] && ! qemu-system-aarch64 -device help 2>/dev/null | grep -q '"virtio-gpu-gl-pci"'; then
		echo "gpu:      $(command -v qemu-system-aarch64) has no virtio-gpu-gl-pci -- 2D" >&2
		GPU_MODE=2d
	fi
fi

# kill -0 fails on a process this user may not signal -- QEMU under sudo
# (--bridged) -- though it runs; ps does not care whose it is.
alive() {
	kill -0 "$1" 2>/dev/null || ps -p "$1" >/dev/null 2>&1
}

# This run's private directory: the keys handed to the guest, the QMP event
# socket, what QMP reported. Not in a path with a space or a comma: QEMU's
# guestfwd splits its command at spaces, and its option parser at commas.
RUN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/renku-arm64.XXXXXX" 2>/dev/null || true)"
case "$RUN_DIR" in
	""|*" "*|*,*) RUN_DIR="$(mktemp -d /tmp/renku-arm64.XXXXXX)" ;;
esac
chmod 700 "$RUN_DIR"
new_key() {
	od -An -tx1 -N16 /dev/urandom | tr -d ' \n'
}
SHARE_KEY="${RENKU_SHARE_KEY:-$(new_key)}"
case "$SHARE_KEY" in
	*[!A-Za-z0-9]*) echo "RENKU_SHARE_KEY: letters and digits only" >&2; exit 1 ;;
esac
[ "${#SHARE_KEY}" -ge 16 ] || { echo "RENKU_SHARE_KEY: 16 characters or more" >&2; exit 1; }
CONTROL_KEY="$(new_key)"
( umask 077; printf '%s\n%s\n' "$SHARE_KEY" "$CONTROL_KEY" > "$RUN_DIR/keys" )
EVENTS="$RUN_DIR/events.qmp"
# Replaced by the full cleanup once QEMU runs.
trap 'rm -rf "$RUN_DIR"' EXIT

# The disk the guest boots from, which clean copies are taken of.
LIVE_OVERLAY="$(dirname "$DISK")/renku-arm64-live-overlay.qcow2"
BOOT_IMAGE="$DISK"
[ "$LIVE" = "1" ] && BOOT_IMAGE="$LIVE_OVERLAY"
SNAPSHOT="${RENKU_SNAPSHOT:-1}"
# The live session's home folder (see "Home folder" above).
HOME_VOLUME="${RENKU_HOME_VOLUME:-1}"
[ "$LIVE" = "1" ] || HOME_VOLUME=0
HOME_DISK="${RENKU_HOME_DISK:-$(dirname "$DISK")/renku-arm64-live-home.qcow2}"
FIRST_RUN=0	# 1: the home disk was made for this run (below)
# Every disk a clean copy is kept of.
SNAPSHOT_IMAGES=("$BOOT_IMAGE")
[ "$HOME_VOLUME" = "1" ] && SNAPSHOT_IMAGES+=("$HOME_DISK")

# A copy that shares its blocks with the original (APFS clone, reflink):
# instant and free until either changes. Never a full copy -- that is many
# GB, every clean shutdown. Fails where the filesystem has no clones.
clone_file() {	# $1 = from, $2 = to
	local tmp="$2.tmp.$$"
	rm -f "$tmp"
	case "$OS" in
		Darwin) cp -c "$1" "$tmp" 2>/dev/null ;;
		# (a reflink where the filesystem has them, Btrfs or XFS; a full,
		# sparse copy elsewhere -- ext4, a Raspberry Pi's)
		*)      cp --reflink=auto --sparse=always "$1" "$tmp" 2>/dev/null ;;
	esac || { rm -f "$tmp"; return 1; }
	mv -f "$tmp" "$2"
}

# Keeps files out of Time Machine's backups (tmutil's sticky exclusion, an
# extended attribute on the file; an APFS clone keeps it). Only what can be
# made again: the ISO, the live overlay when the home folder is on a disk of
# its own (the system alone, a new one with every release), and the clean
# and before-restore copies -- each as large as its disk, and every clean
# shutdown makes them new. Never the home disk, nor an installed disk ($DISK
# outside --live), which hold the user's files. RENKU_TM_EXCLUDE=0 leaves
# everything to Time Machine.
tm_exclude() {
	[ "${RENKU_TM_EXCLUDE:-1}" = "1" ] && [ "$OS" = "Darwin" ] || return 0
	command -v tmutil >/dev/null 2>&1 || return 0
	local file
	for file in "$@"; do
		[ -e "$file" ] || continue
		tmutil isexcluded "$file" 2>/dev/null | grep -q '^\[Excluded\]' && continue
		tmutil addexclusion "$file" >/dev/null 2>&1 || true
	done
}

if [ "$RESTORE" = "1" ]; then
	restored=0
	for image in "${SNAPSHOT_IMAGES[@]}"; do
		[ -f "$image.clean" ] || continue
		if [ -f "$image" ]; then
			mv -f "$image" "$image.before-restore"
		fi
		clone_file "$image.clean" "$image" \
			|| cp "$image.clean" "$image" \
			|| { echo "could not restore $image.clean" >&2; exit 1; }
		echo "restored:  $image from the clean copy of $(date -r "$image.clean" '+%Y-%m-%d %H:%M') (the one it replaced is $image.before-restore)"
		restored=1
	done
	[ "$restored" = "1" ] || { echo "no clean copy to restore: $BOOT_IMAGE.clean does not exist" >&2; exit 1; }
fi

# Saved sessions (see "Suspend and resume" above). STATE holds the guest's
# memory and devices, STATE.info what it belongs to: the disks as they were
# when QEMU quit (path, size, modified), QEMU's version, the vCPU count and
# the keys the guest was given -- it keeps them, so a resumed run hands it
# the same ones.
RESUME="${RENKU_RESUME:-1}"
[ "$INSTALL" = "1" ] && RESUME=0    # the installer's overlay is made anew
[ "$BRIDGED" = "1" ] && RESUME=0    # QEMU under sudo, and vmnet does not migrate
[ "$GPU_MODE" = virgl ] && RESUME=0  # virgl's state does not migrate
# nor a virtio-9p folder the guest has mounted: QEMU refuses to migrate then
{ [ "${RENKU_MAC_FOLDER_9P:-0}" = "1" ] || [ -n "${RENKU_9P_FOLDER:-}" ]; } && RESUME=0
STATE="$BOOT_IMAGE.vmstate"
STATE_IMAGES=("${SNAPSHOT_IMAGES[@]}")
[ "$LIVE" = "1" ] && STATE_IMAGES+=("$ISO")
disk_fingerprint() {
	local f
	for f in "${STATE_IMAGES[@]}"; do
		if [ -e "$f" ]; then
			# (GNU stat's -f is the file system's, with its free space)
			if [ "$OS" = "Darwin" ]; then
				stat -f 'disk %z %m %N' "$f"
			else
				stat -c 'disk %s %Y %n' "$f"
			fi
		else
			echo "disk none $f"
		fi
	done
}
qemu_version() {
	qemu-system-aarch64 --version 2>/dev/null | head -1
}
RESUMING=0
RESUME_SMP=""
if [ -f "$STATE" ] || [ -f "$STATE.info" ]; then
	why=""
	if [ "$RESUME" != "1" ] && [ "$GPU_MODE" = virgl ]; then
		why="RenkuOS starts with virgl (OpenGL on the Mac's GPU), which cannot pick one up -- RENKU_GPU=2d (renkuos --gpu 2d) does"
	elif [ "$RESUME" != "1" ]; then
		why="RENKU_RESUME=0 (or --install, --bridged, a virtio-9p folder)"
	elif [ "$RESTORE" = "1" ]; then
		why="--restore put back the clean copies"
	elif [ ! -f "$STATE" ] || [ ! -f "$STATE.info" ]; then
		why="it is incomplete"
	elif [ "$(sed -n 's/^qemu //p' "$STATE.info")" != "$(qemu_version)" ]; then
		why="QEMU changed since ($(qemu_version))"
	elif [ "$(grep '^disk ' "$STATE.info")" != "$(disk_fingerprint)" ]; then
		why="the disks changed since"
	elif [ "$(sed -n 's/^boot_bus //p' "$STATE.info")" != "${RENKU_BOOT_BUS:-virtio}" ]; then
		# (a session saved before RENKU_BOOT_BUS has none: it was on USB)
		why="the boot disk is on ${RENKU_BOOT_BUS:-virtio} now, not where the session was saved"
	fi
	if [ -z "$why" ]; then
		RESUMING=1
		RESUME_SMP="$(sed -n 's/^smp //p' "$STATE.info")"
		case "$RESUME_SMP" in ''|*[!0-9]*) RESUME_SMP=4 ;; esac
		if [ -z "${RENKU_SHARE_KEY:-}" ]; then
			SHARE_KEY="$(sed -n 's/^share_key //p' "$STATE.info")"
		fi
		CONTROL_KEY="$(sed -n 's/^control_key //p' "$STATE.info")"
		( umask 077; printf '%s\n%s\n' "$SHARE_KEY" "$CONTROL_KEY" > "$RUN_DIR/keys" )
	else
		echo "resume:   the saved session is not used: $why -- starting afresh, as after a power cut (--restore boots the last clean copy)" >&2
		rm -f "$STATE" "$STATE.info" "$STATE.part"
	fi
fi
# (auto, with a session saved in 2D: this run is 2D, and saves none)
if [ "$GPU_RESUME_2D" = 1 ]; then
	[ "$RESUMING" = 1 ] && echo "gpu:      2D this once, to pick up the session saved in 2D; quitting shuts RenkuOS down, and the next start has OpenGL on the Mac's GPU (virgl)"
	RESUME=0
fi

# A --bridged run execs qemu through sudo, so the QMP socket and serial log
# it creates end up root-owned; a later plain run, as a normal user, can't
# reuse or overwrite them (/tmp's sticky bit blocks removing the socket,
# and the log file's permissions block reopening it for write). Giving
# --bridged its own filenames avoids that collision entirely instead of
# trying to clean up across privilege levels.
QMP="${RENKU_QMP:-/tmp/renku-arm64.qmp}"
SERIAL="${RENKU_SERIAL:-$DIR/serial.log}"
SSH_PORT="${RENKU_SSH_PORT:-2222}"
SHARE="${RENKU_SHARE:-1}"
[ "$OS" = "Darwin" ] || SHARE=0
SHARE_PORT="${RENKU_SHARE_PORT:-2280}"
SHARE_BASE="http://127.0.0.1:$SHARE_PORT"
SHARE_MNT="${RENKU_SHARE_MNT:-$HOME/Library/Application Support/Renku/RenkuOS}"

# A report of the last run, for a bug report (see "Reports" above). $1 says
# why. Prints where it is and the link to a new issue; never fails the run.
REPO="${RENKU_REPO:-rainygirl/renkuos-arm64}"
make_report() {
	local why="$1" dir="${RENKU_REPORT_DIR:-$DIR/reports}" name work file url summary mode i
	name="renku-report-$(date '+%Y%m%d-%H%M%S')"
	work="$RUN_DIR/$name"
	mkdir -p "$dir" "$work" 2>/dev/null || return 0
	redact() {
		sed -e "s#$HOME#~#g" -e "s#$SHARE_KEY#<share key>#g" -e "s#$CONTROL_KEY#<control key>#g"
	}
	mode=disk; [ "$LIVE" = "1" ] && mode=live; [ "$INSTALL" = "1" ] && mode=install
	{
		echo "reason:   $why"
		echo "date:     $(date -u '+%Y-%m-%d %H:%M UTC')"
		echo "mode:     $mode"
		echo "accel:    ${ACCEL:-?} (cpu ${CPU:-?}), screen ${RES:-?}, memory ${RENKU_MEM:-8192} MB"
		echo "host:     $(uname -srm)"
		if [ "$OS" = "Darwin" ]; then
			echo "macOS:    $(sw_vers -productVersion 2>/dev/null) ($(sw_vers -buildVersion 2>/dev/null))"
			echo "model:    $(sysctl -n hw.model 2>/dev/null), $(sysctl -n machdep.cpu.brand_string 2>/dev/null), $(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1073741824 )) GB"
		fi
		echo "qemu:     $("$(command -v qemu-system-aarch64 || echo false)" --version 2>/dev/null | head -1)"
		if [ -f "$ISO" ]; then
			echo "medium:   $(basename "$ISO"), $(wc -c < "$ISO" | tr -d ' ') bytes, $(date -r "$ISO" '+%Y-%m-%d %H:%M')"
		fi
		[ -f "$DIR/renku-arm64-live.tag" ] && echo "release:  $(cat "$DIR/renku-arm64-live.tag")"
		echo "launcher: $(shasum -a 256 "${BASH_SOURCE[0]}" 2>/dev/null | cut -c1-12)"
	} 2>/dev/null | redact > "$work/summary.txt"
	[ -f "$SERIAL" ] && redact < "$SERIAL" > "$work/serial.log" 2>/dev/null
	[ -f "$SERIAL.qemu-args" ] && redact < "$SERIAL.qemu-args" > "$work/qemu-args.txt" 2>/dev/null
	# the runs before it too: the crash may be in one of those
	for i in 1 2 3; do
		[ -f "$SERIAL.$i" ] && redact < "$SERIAL.$i" > "$work/serial-previous-$i.log" 2>/dev/null
	done
	[ -f "$DIR/qemu.log" ] && redact < "$DIR/qemu.log" > "$work/launcher.log" 2>/dev/null
	# the last few crashes in RenkuOS (0075)
	ls -t "$dir/crashes" 2>/dev/null | grep '\.report$' | head -5 | while IFS= read -r i; do
		mkdir -p "$work/crashes" && redact < "$dir/crashes/$i" > "$work/crashes/$i" 2>/dev/null
	done
	if command -v zip >/dev/null 2>&1; then
		file="$dir/$name.zip"
		(cd "$RUN_DIR" && zip -qr "$file" "$name") || return 0
	else
		file="$dir/$name.tar.gz"
		tar czf "$file" -C "$RUN_DIR" "$name" || return 0
	fi

	summary="$(cat "$work/summary.txt")"
	if [ -f "$work/serial.log" ]; then
		summary="$summary

last lines of the serial console:
$(tail -n 40 "$work/serial.log" | cut -c1-200)"
	fi
	url="https://github.com/$REPO/issues/new?template=bug_report.yml&title=$(printf '%s' "$why" \
		| perl -0777 -pe 's/([^A-Za-z0-9_.~-])/sprintf("%%%02X", ord($1))/ge')&diagnostics=$(printf '%s' "${summary:0:5000}" \
		| perl -0777 -pe 's/([^A-Za-z0-9_.~-])/sprintf("%%%02X", ord($1))/ge')"
	echo "report:   $file" >&2
	echo "          open an issue with it attached: $url" >&2
	if [ "$OS" = "Darwin" ]; then
		# the launcher's output is a log file when MacRenkuOS runs it: also a
		# link to double-click, next to the report
		printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict><key>URL</key><string>%s</string></dict></plist>\n' \
			"$(printf '%s' "$url" | sed 's/&/\&amp;/g')" > "$dir/$name - open an issue.webloc" 2>/dev/null || true
		[ "$HEADLESS" = "1" ] || open -R "$file" 2>/dev/null || true
	fi
	return 0
}

# --status: what is there and whether it runs, without starting anything
# (safe next to a running guest: it only reads).
show_status() {
	local file pid when virtual tm clean
	echo "release:  $(cat "$(dirname "$ISO")/renku-arm64-live.tag" 2>/dev/null || cat "$DIR/renku-arm64-live.tag" 2>/dev/null || echo unknown)${RENKU_LATEST_TAG:+ (latest: $RENKU_LATEST_TAG)}"
	if [ -f "$ISO" ]; then
		echo "ISO:      $ISO, $(du -h "$ISO" | cut -f1 | tr -d ' '), $(date -r "$ISO" '+%Y-%m-%d %H:%M')"
	else
		echo "ISO:      $ISO (not downloaded)"
	fi
	pid="$(pgrep -f "qemu-system-aarch64.*($LIVE_OVERLAY|$DISK)" 2>/dev/null | head -1 || true)"
	if [ -n "$pid" ]; then
		echo "running:  yes, QEMU pid $pid for $(ps -o etime= -p "$pid" | tr -d ' ')"
	else
		echo "running:  no"
	fi
	for file in "$LIVE_OVERLAY" "$HOME_DISK" "$DISK"; do
		[ -f "$file" ] || continue
		virtual="$(qemu-img info -U "$file" 2>/dev/null | sed -n 's/^virtual size: \([^(]*\) (.*/\1/p' | sed 's/ *$//')"
		tm=""
		if [ "$OS" = "Darwin" ] && command -v tmutil >/dev/null 2>&1; then
			if xattr "$file" 2>/dev/null | grep -q com_apple_backup_excludeItem; then
				tm=", not in Time Machine"
			else
				tm=", in Time Machine"
			fi
		fi
		clean="no clean copy"
		[ -f "$file.clean" ] && clean="clean copy of $(date -r "$file.clean" '+%Y-%m-%d %H:%M')"
		echo "disk:     $(basename "$file"): $(du -h "$file" | cut -f1 | tr -d ' ') used of ${virtual:-?}$tm; $clean"
	done
	[ -f "$BOOT_IMAGE.vmstate" ] && echo "saved:    a session saved $(date -r "$BOOT_IMAGE.vmstate" '+%Y-%m-%d %H:%M') ($(du -h "$BOOT_IMAGE.vmstate" | cut -f1 | tr -d ' ')), picked up at the next start"
	[ -f "$ISO.next" ] && echo "update:   RenkuOS $(cat "$ISO.next.tag" 2>/dev/null) downloaded; put in place when RenkuOS shuts down"
	[ "$SHARE" = "1" ] && mount | grep -qF " on $SHARE_MNT (" && echo "shared:   mounted at $SHARE_MNT"
	when="$(ls -t "${RENKU_REPORT_DIR:-$DIR/reports}"/renku-report-*.zip "${RENKU_REPORT_DIR:-$DIR/reports}"/renku-report-*.tar.gz 2>/dev/null | head -1 || true)"
	[ -n "$when" ] && echo "report:   last one $when"
	[ -f "$SERIAL" ] && echo "serial:   $SERIAL (last run), $(date -r "$SERIAL" '+%Y-%m-%d %H:%M')"
	return 0
}
# What --clean takes away (see "Disk space" above), one path a line: left
# over from an interrupted download or copy, the copies a --restore set
# aside, reports, crash reports and serial logs older than RENKU_CLEAN_DAYS
# (30). Never a disk, its clean copy, a saved session or a downloaded
# update.
cleanable() {
	local data dir days="${RENKU_CLEAN_DAYS:-30}"
	data="$(dirname "$DISK")"
	dir="${RENKU_REPORT_DIR:-$DIR/reports}"
	find "$data" -maxdepth 1 -type f \( -name '*.tmp.*' -o -name '*.before-restore' \
		-o -name 'renku-arm64-live.iso.part' -o -name 'renku-arm64-live.iso.gz.part' \
		-o -name '*.vmstate.part' \) 2>/dev/null
	find "$dir" "$dir/crashes" -maxdepth 1 -type f -mtime +"$days" \
		\( -name 'renku-report-*' -o -name '*.report' \) 2>/dev/null
	find "$(dirname "$SERIAL")" -maxdepth 1 -type f -name "$(basename "$SERIAL").[0-9]*" \
		-mtime +"$days" 2>/dev/null
	return 0
}
space_of() {	# what files take on the disk, from stdin: "123M"
	local kb=0 f
	while IFS= read -r f; do
		[ -f "$f" ] && kb=$((kb + $(du -k "$f" | cut -f1)))
	done
	if [ "$kb" -ge 1048576 ]; then
		echo "$((kb / 1048576)).$(( (kb % 1048576) * 10 / 1048576 ))G"
	elif [ "$kb" -ge 1024 ]; then
		echo "$((kb / 1024))M"
	else
		echo "${kb}K"
	fi
}
if [ "$STATUS" = "1" ]; then
	show_status
	echo "space:    $(find "$(dirname "$DISK")" -maxdepth 1 -type f 2>/dev/null | space_of) in $(dirname "$DISK") (clones counted whole); --clean would free $(cleanable | space_of)"
	exit 0
fi
if [ "$CLEAN" = "1" ]; then
	if pgrep -f "qemu-system-aarch64.*($LIVE_OVERLAY|$DISK)" >/dev/null 2>&1; then
		echo "RenkuOS is running: --clean leaves what it may be writing alone; run it again once RenkuOS is shut down" >&2
		exit 1
	fi
	freed="$(cleanable | space_of)"
	cleanable | while IFS= read -r f; do
		rm -f "$f" && echo "removed:  $f"
	done
	echo "freed:    $freed"
	exit 0
fi

# Shortcuts on the Mac to RenkuOS's applications (see "Mac shortcuts"
# above): the list renku_mac (0074) wrote, as the Mac side keeps it.
APPS_MIRROR="$(dirname "$DISK")/renku-apps"
MAC_APPS_DIR="${RENKU_MAC_APPS_DIR:-$HOME/Applications/RenkuOS}"
OPEN_SPOOL="$(dirname "$DISK")/renku-open"
# What a shortcut runs: the command that started this one, when it says
# (qemu-renkuos.sh, MacRenkuOS), else this launcher on the same files.
shortcut_command() {
	if [ -n "${RENKU_SHORTCUT_CMD:-}" ]; then
		printf '%s\n' "$RENKU_SHORTCUT_CMD" --seamless
	else
		printf '%s\n' /usr/bin/env "RENKU_ISO=$ISO" "RENKU_DISK=$DISK" "$DIR/run-qemu-renku-arm64.sh"
		[ "$LIVE" = "1" ] && echo --live
		echo --seamless
	fi
}
if [ "$MAC_APPS" = "1" ]; then
	[ -f "$DIR/tools/mac-apps.pl" ] || { echo "tools/mac-apps.pl is missing next to this script" >&2; exit 1; }
	command=()
	while IFS= read -r line; do command+=("$line"); done < <(shortcut_command)
	count="$(perl "$DIR/tools/mac-apps.pl" "$APPS_MIRROR" "$MAC_APPS_DIR" "${command[@]}")" || exit 1
	echo "shortcuts: $count of RenkuOS's applications in $MAC_APPS_DIR (kept up to date while RenkuOS runs; delete the folder to remove them)"
	exit 0
fi
if [ -n "$OPEN_APP" ]; then
	case "$OPEN_APP" in
		*/*) ;;
		*) echo "--open takes an application's signature (application/x-vnd.Haiku-WebPositive)" >&2; exit 1 ;;
	esac
	case "$OPEN_APP" in
		*[!A-Za-z0-9./+_-]*) echo "--open: not a signature: $OPEN_APP" >&2; exit 1 ;;
	esac
	# taken by the running launcher's bridge, or by this one's once
	# RenkuOS is up
	mkdir -p "$OPEN_SPOOL"
	printf '%s\n' "$OPEN_APP" > "$OPEN_SPOOL/.$$"
	mv "$OPEN_SPOOL/.$$" "$OPEN_SPOOL/$(date +%s)-$$"
	if pgrep -f "qemu-system-aarch64.*$([ "$LIVE" = "1" ] && echo "$LIVE_OVERLAY" || echo "$DISK")" >/dev/null 2>&1; then
		echo "open:     asked RenkuOS to open $OPEN_APP"
		exit 0
	fi
fi
if [ "${RENKU_USB:-}" = "list" ]; then
	# hubs left out: nothing to hand over
	if [ "$OS" = "Darwin" ]; then
		ioreg -p IOUSB -l -w0 | perl -ne '
			sub out { printf("%04x:%04x  %s\n", $v, $p, $n) if defined $v && $c != 9 }
			if (/\+-o (.+?)\@[0-9a-f]+\s+<class/) { out(); $n = $1; undef $v; $c = -1 }
			$v = $1 if /"idVendor" = (\d+)/; $p = $1 if /"idProduct" = (\d+)/;
			$c = $1 if /"bDeviceClass" = (\d+)/;
			END { out() }' | sort -u
	else
		lsusb
	fi
	exit 0
fi
# RENKU_USB="046d:0942 0fd9:0080": USB devices of this Mac handed to the
# guest, by vendor:product (RENKU_USB=list shows them), on an xhci
# controller of their own -- the keyboard and tablet's controller stops
# working with four devices on it. A device need not be plugged in yet:
# QEMU takes it when it appears. macOS keeps a device its own drivers use
# (a USB stick, a keyboard): QEMU then logs that it could not claim it and
# the guest never sees it. Eject a stick in the Finder first; some devices
# are only released to a QEMU run as root.
USB_ARGS=()
if [ -n "${RENKU_USB:-}" ]; then
	usb_n=0
	for usb in ${RENKU_USB//,/ }; do
		case "$usb" in
			[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]) ;;
			*) echo "RENKU_USB: \"$usb\" is not vendor:product, four hex digits each (RENKU_USB=list shows them)" >&2; exit 1 ;;
		esac
		[ "$usb_n" = 0 ] && USB_ARGS=(-device qemu-xhci,id=usbhost)
		USB_ARGS+=(-device "usb-host,bus=usbhost.0,vendorid=0x${usb%:*},productid=0x${usb#*:}")
		usb_n=$((usb_n + 1))
	done
fi

if [ "$REPORT" = "1" ]; then
	make_report "report requested by hand (--report)"
	exit 0
fi
# A QMP socket something still answers on belongs to a QEMU running now
# (another instance started with the same RENKU_QMP): removing it would cut
# that one off from its clean shutdown.
if [ -S "$QMP" ] && perl -MIO::Socket::UNIX -e 'exit(IO::Socket::UNIX->new(Peer => shift) ? 0 : 1)' "$QMP" 2>/dev/null; then
	echo "another QEMU is using $QMP -- give this one its own RENKU_QMP (and RENKU_DISK, RENKU_SERIAL, RENKU_SSH_PORT, RENKU_SHARE_PORT)" >&2
	exit 1
fi

# RENKU_FORWARD="8080:80 udp:5353:53": more ports forwarded from this Mac
# (127.0.0.1 only) to the guest, [tcp|udp:]<Mac port>:<guest port>, separated
# by spaces or commas; one number forwards that port to the same one.
EXTRA_FWD=""; FORWARDS=""
fwd_specs="${RENKU_FORWARD:-}"
for spec in ${fwd_specs//,/ }; do
	proto=tcp
	case "$spec" in tcp:*|udp:*) proto="${spec%%:*}"; spec="${spec#*:}" ;; esac
	case "$spec" in *:*) host_port="${spec%%:*}"; guest_port="${spec#*:}" ;; *) host_port="$spec"; guest_port="$spec" ;; esac
	for port in "$host_port" "$guest_port"; do
		case "$port" in
			''|*[!0-9]*) echo "RENKU_FORWARD: '$spec' is not [tcp|udp:]<Mac port>:<guest port>" >&2; exit 1 ;;
		esac
		if [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
			echo "RENKU_FORWARD: port $port is out of range" >&2; exit 1
		fi
	done
	if [ "$proto" = tcp ] && { [ "$host_port" = "$SSH_PORT" ] || [ "$host_port" = "$SHARE_PORT" ]; }; then
		echo "RENKU_FORWARD: Mac port $host_port is already the SSH or share port" >&2; exit 1
	fi
	EXTRA_FWD="$EXTRA_FWD,hostfwd=$proto:127.0.0.1:$host_port-:$guest_port"
	FORWARDS="${FORWARDS:+$FORWARDS, }$proto 127.0.0.1:$host_port -> guest $guest_port"
done
# renku_webdavd's port is forwarded even with RENKU_SHARE=0: the shutdown
# request goes through it too. The guestfwd hands the guest this run's keys.
# Printing (arm64-patch 0057): the Mac's printers appear in RenkuOS as PDF
# printers. The guest reads the list at 10.0.2.100:2282 -- "queue<TAB>name
# <TAB>1 for the default" after a first line "# renku printers", from
# lpstat -- and prints to the Mac's CUPS at 10.0.2.100:631. macOS's CUPS
# listens on no TCP port, only on its socket, and refuses a request whose
# Host is not its own; cups-relay.pl, started by QEMU for each connection,
# hands the request to the socket with Host: localhost. CUPS takes PDF for
# every printer it has. RENKU_PRINTERS=0 offers neither, and the guest then
# leaves its printers as they are. For tests: RENKU_CUPS_SOCKET is another
# socket to hand the guest's requests to, RENKU_PRINTERS_LIST a list to
# offer instead of lpstat's.
PRINT_FWD=""
CUPS_SOCKET="${RENKU_CUPS_SOCKET:-}"
if [ -z "$CUPS_SOCKET" ]; then
	for sock in /private/var/run/cupsd /run/cups/cups.sock /var/run/cups/cups.sock; do
		[ -S "$sock" ] && { CUPS_SOCKET="$sock"; break; }
	done
fi
if [ "${RENKU_PRINTERS:-1}" = "1" ] && [ -n "$CUPS_SOCKET" ] \
	&& { [ -n "${RENKU_PRINTERS_LIST:-}" ] || command -v lpstat >/dev/null 2>&1; }; then
	# (no lpstat, as on a Linux host with only RENKU_PRINTERS_LIST: a failed
	# pipeline here would end this script, set -e and pipefail)
	mac_default="$(lpstat -d 2>/dev/null | sed -n 's/^system default destination: //p' || true)"
	if [ -n "${RENKU_PRINTERS_LIST:-}" ]; then
		cp "$RENKU_PRINTERS_LIST" "$RUN_DIR/printers"
	else {
		echo "# renku printers"
		lpstat -e 2>/dev/null | while IFS= read -r queue; do
			[ -n "$queue" ] || continue
			name="$(lpstat -l -p "$queue" 2>/dev/null | sed -n 's/^[[:space:]]*Description: //p' | head -1 | tr -d '\t' || true)"
			printf '%s\t%s\t%s\n' "$queue" "${name:-$queue}" "$([ "$queue" = "$mac_default" ] && echo 1 || echo 0)"
		done
	} > "$RUN_DIR/printers"
	fi
	cat > "$RUN_DIR/cups-relay.pl" <<'RELAY'
# One connection from the guest to the Mac's CUPS socket, its Host header
# made "localhost" (see "Printing" in run-qemu-renku-arm64.sh).
use strict;
use IO::Socket::UNIX;
use IO::Select;
my $cups = IO::Socket::UNIX->new(Peer => $ARGV[0]) or exit 1;
binmode STDIN; binmode STDOUT;
my ($head, $buf, $end) = ("", "", -1);
while (($end = index($head, "\r\n\r\n")) < 0) {
	my $n = sysread(STDIN, $buf, 65536);
	exit 0 unless $n;
	$head .= $buf;
}
$end += 4;
my ($headers, $rest) = (substr($head, 0, $end), substr($head, $end));
$headers =~ s/^Host:[^\r\n]*/Host: localhost/mi;
syswrite($cups, $headers . $rest);
my $select = IO::Select->new(\*STDIN, $cups);
while (my @ready = $select->can_read) {
	for my $from (@ready) {
		my $n = sysread($from, $buf, 65536);
		if (!$n) {
			exit 0 if $from == $cups;
			# the guest is done sending: CUPS closes once it has answered
			# (half-closing its side made CUPS drop the answer)
			$select->remove($from);
			next;
		}
		syswrite($from == $cups ? \*STDOUT : $cups, $buf);
	}
}
RELAY
	PRINT_FWD=",guestfwd=tcp:10.0.2.100:2282-cmd:cat $RUN_DIR/printers,guestfwd=tcp:10.0.2.100:631-cmd:perl $RUN_DIR/cups-relay.pl $CUPS_SOCKET"
fi
# A folder of the Mac as a volume of RenkuOS (arm64-patch 0064; see "The
# guest's home folder" above). The folder is reached through a link in
# RUN_DIR, the server and its name file are there too: guestfwd splits at
# spaces and commas, and a folder's path may hold either.
MAC_FOLDER_FWD=""
MAC_FOLDER_VIA=""
NINEP_ARGS=()
MAC_FOLDER="${RENKU_MAC_FOLDER-$HOME/RenkuOS}"
if [ "$MAC_FOLDER" != "0" ] && [ -n "$MAC_FOLDER" ] && [ -f "$DIR/tools/mac-folder.pl" ]; then
	if [ -z "${RENKU_MAC_FOLDER:-}" ]; then
		mkdir -p "$MAC_FOLDER" 2>/dev/null || true
		mac_folder_name="Mac"
	else
		mac_folder_name="$(basename "$MAC_FOLDER")"
	fi
	if [ -d "$MAC_FOLDER" ]; then
		ln -s "$(cd "$MAC_FOLDER" && pwd)" "$RUN_DIR/mac-folder"
		if [ "${RENKU_MAC_FOLDER_9P:-0}" = "1" ]; then
			# The volume's name rides in the tag, "renku_mac:<name>" (0119),
			# when it fits QEMU's 31 bytes.
			tag="renku_mac:$mac_folder_name"
			case "$tag" in *,*) tag="renku_mac:Mac" ;; esac
			[ "$(printf '%s' "$tag" | wc -c)" -le 31 ] || tag="renku_mac:Mac"
			NINEP_ARGS+=(-fsdev "local,id=mac9p,path=${RUN_DIR//,/,,}/mac-folder,security_model=none"
				-device "virtio-9p-pci,fsdev=mac9p,mount_tag=$tag,disable-legacy=on")
			MAC_FOLDER_VIA="virtio-9p"
		else
			cp "$DIR/tools/mac-folder.pl" "$RUN_DIR/mac-folder.pl"
			printf '%s\n' "$mac_folder_name" > "$RUN_DIR/mac-folder-name"
			MAC_FOLDER_FWD=",guestfwd=tcp:10.0.2.100:2284-cmd:perl $RUN_DIR/mac-folder.pl $RUN_DIR/mac-folder $RUN_DIR/mac-folder-name"
		fi
	else
		echo "RENKU_MAC_FOLDER: $MAC_FOLDER is not a folder; RenkuOS gets none" >&2
		MAC_FOLDER=""
	fi
else
	MAC_FOLDER=""
fi
# One more folder over virtio-9p (0119), as /<tag> in RenkuOS.
NINEP_FOLDER=""
if [ -n "${RENKU_9P_FOLDER:-}" ]; then
	if [ -d "$RENKU_9P_FOLDER" ]; then
		NINEP_TAG="$(printf '%s' "$(basename "$RENKU_9P_FOLDER")" | LC_ALL=C tr -c 'A-Za-z0-9._-' '_' | cut -c1-31)"
		case "$NINEP_TAG" in ""|.*|renku_mac*) NINEP_TAG="host_folder" ;; esac
		ln -s "$(cd "$RENKU_9P_FOLDER" && pwd)" "$RUN_DIR/9p-folder"
		NINEP_ARGS+=(-fsdev "local,id=host9p,path=${RUN_DIR//,/,,}/9p-folder,security_model=none"
			-device "virtio-9p-pci,fsdev=host9p,mount_tag=$NINEP_TAG,disable-legacy=on")
		NINEP_FOLDER="$RENKU_9P_FOLDER"
	else
		echo "RENKU_9P_FOLDER: $RENKU_9P_FOLDER is not a folder; RenkuOS gets none" >&2
	fi
fi

# Smooth scrolling (arm64-patch 0060): QEMU hands the guest a trackpad's
# scrolling a whole wheel notch per event; the dylib sends the trackpad's
# own amounts to renku_scroll (guest port 2283) instead, through a port of
# the Mac's own picked here. RENKU_SCROLL=0 leaves scrolling to QEMU.
SCROLL_FWD=""
SCROLL_PORT=""
# (a RENKU_SCROLL_PORT given is forwarded without a window too: the tests
# reach the device the way the dylib does, from 10.0.2.2)
# (on a Mac: nothing else sends the trackpad's amounts)
if { { [ "$HEADLESS" = "0" ] && [ "$OS" = "Darwin" ]; } || [ -n "${RENKU_SCROLL_PORT:-}" ]; } && [ "${RENKU_SCROLL:-1}" = "1" ]; then
	SCROLL_PORT="${RENKU_SCROLL_PORT:-$(perl -MIO::Socket::INET -e 'print IO::Socket::INET->new(Listen => 1, LocalAddr => "127.0.0.1", LocalPort => 0)->sockport')}"
	[ -n "$SCROLL_PORT" ] && SCROLL_FWD=",hostfwd=tcp:127.0.0.1:$SCROLL_PORT-:2283"
fi
# Seamless (arm64-patch 0067; see "Seamless" above): renku_windows' port
# 2286, through a port of the Mac's own, and a QMP monitor for the dylib.
SEAM_FWD=""
SEAM_PORT=""
SEAM_QMP=""
if [ "$OS" = "Darwin" ] && [ "$HEADLESS" = "0" ] && [ "${RENKU_SEAMLESS:-1}" = "1" ]; then
	SEAM_PORT="${RENKU_SEAMLESS_PORT:-$(perl -MIO::Socket::INET -e 'print IO::Socket::INET->new(Listen => 1, LocalAddr => "127.0.0.1", LocalPort => 0)->sockport')}"
	[ -n "$SEAM_PORT" ] && SEAM_FWD=",hostfwd=tcp:127.0.0.1:$SEAM_PORT-:2286"
	SEAM_QMP="$RUN_DIR/seamless.qmp"
fi
# The clipboard (arm64-patch 0065; see "Clipboard" above): renku_clipboard's
# port 2285, through a port of the Mac's own picked here, for the dylib.
CLIP_FWD=""
CLIP_PORT=""
if [ "$OS" = "Darwin" ] && [ "${RENKU_CLIPBOARD:-1}" = "1" ]; then
	CLIP_PORT="${RENKU_CLIPBOARD_PORT:-$(perl -MIO::Socket::INET -e 'print IO::Socket::INET->new(Listen => 1, LocalAddr => "127.0.0.1", LocalPort => 0)->sockport')}"
	[ -n "$CLIP_PORT" ] && CLIP_FWD=",hostfwd=tcp:127.0.0.1:$CLIP_PORT-:2285"
fi
# Linux, with a window: tools/linux-clipboard.py instead of the dylib, with
# wl-clipboard or xclip (see "Linux" above)
LINUX_CLIP=0
if [ "$OS" != "Darwin" ] && [ "$HEADLESS" = "0" ] && [ "${RENKU_CLIPBOARD:-1}" = "1" ]; then
	if ! command -v python3 >/dev/null 2>&1 || [ ! -f "$DIR/tools/linux-clipboard.py" ]; then
		echo "clipboard: off (needs python3 and tools/linux-clipboard.py)" >&2
	elif { [ -n "${WAYLAND_DISPLAY:-}" ] && command -v wl-paste >/dev/null 2>&1 && command -v wl-copy >/dev/null 2>&1; } \
		|| { [ -n "${DISPLAY:-}" ] && command -v xclip >/dev/null 2>&1; }; then
		CLIP_PORT="${RENKU_CLIPBOARD_PORT:-$(perl -MIO::Socket::INET -e 'print IO::Socket::INET->new(Listen => 1, LocalAddr => "127.0.0.1", LocalPort => 0)->sockport')}"
		[ -n "$CLIP_PORT" ] && CLIP_FWD=",hostfwd=tcp:127.0.0.1:$CLIP_PORT-:2285" && LINUX_CLIP=1
	else
		echo "clipboard: off -- install wl-clipboard (Wayland) or xclip (X11) to share it with RenkuOS" >&2
	fi
fi
# The camera (arm64-patch 0111; see "Camera" above): QEMU starts the camera
# helper, or the test pattern, for each connection the guest makes to
# 10.0.2.100:2287; with neither, the guest is told why there is none.
CAMERA_FWD=""
CAMERA_NONE="no camera from this host (RENKU_CAMERA=test gives a test pattern)"
case "${RENKU_CAMERA:-auto}" in
	0)
		CAMERA_NONE="turned off (RENKU_CAMERA=0)" ;;
	test)
		if [ -f "$DIR/tools/camera-test.pl" ]; then
			cp "$DIR/tools/camera-test.pl" "$RUN_DIR/camera-test.pl"
			CAMERA_FWD=",guestfwd=tcp:10.0.2.100:2287-cmd:perl $RUN_DIR/camera-test.pl"
			echo "camera:   a test pattern (RENKU_CAMERA=test)"
		fi ;;
	*)
		if [ "$OS" = "Darwin" ]; then
			CAMERA_BIN="$DIR/tools/qemu-notch/camera"
			if [ ! -x "$CAMERA_BIN" ] && [ -f "$CAMERA_BIN.m" ]; then
				"$DIR/tools/qemu-notch/build.sh" >/dev/null 2>&1 || true
			fi
			camera="$("$CAMERA_BIN" --status 2>/dev/null || echo unknown)"
			if [ "${RENKU_CAMERA:-auto}" = "1" ] && [ "$camera" = "undetermined" ]; then
				echo "camera:   asking macOS for the camera" >&2
				camera="$("$CAMERA_BIN" --ask 2>/dev/null || echo unknown)"
			fi
			if [ "$camera" = "authorized" ]; then
				cp "$CAMERA_BIN" "$RUN_DIR/camera"
				CAMERA_FWD=",guestfwd=tcp:10.0.2.100:2287-cmd:$RUN_DIR/camera"
				echo "camera:   the Mac's, while an app in RenkuOS shows it"
			else
				CAMERA_NONE="not allowed for the Terminal ($camera; RENKU_CAMERA=1 asks)"
				if [ "${RENKU_CAMERA:-auto}" = "1" ]; then
					echo "camera:   none: macOS says $camera for the Terminal (System Settings > Privacy & Security > Camera)" >&2
				fi
			fi
		fi ;;
esac
if [ -z "$CAMERA_FWD" ]; then
	printf 'RENKU-CAMERA 0 %s\n' "$CAMERA_NONE" > "$RUN_DIR/camera-none"
	CAMERA_FWD=",guestfwd=tcp:10.0.2.100:2287-cmd:cat $RUN_DIR/camera-none"
fi
NET_ARGS=(-netdev "user,id=n0,hostfwd=tcp:127.0.0.1:$SSH_PORT-:22,hostfwd=tcp:127.0.0.1:$SHARE_PORT-:2280$EXTRA_FWD$SCROLL_FWD$CLIP_FWD$SEAM_FWD,guestfwd=tcp:10.0.2.100:2281-cmd:/bin/cat $RUN_DIR/keys$PRINT_FWD$MAC_FOLDER_FWD$CAMERA_FWD"
          -device virtio-net-pci,netdev=n0)
RUNNER=()
if [ "$BRIDGED" = "1" ] && [ "$OS" != "Darwin" ]; then
	# QEMU's bridge helper (setuid, or with cap_net_admin) attaches a tap to
	# an existing bridge, as the user (see "Linux" above): no sudo, so no
	# files of root's either
	BRIDGE="${RENKU_NET_BRIDGE:-br0}"
	# what QEMU would only say as "bridge helper failed", said here
	if [ ! -d "/sys/class/net/$BRIDGE/bridge" ]; then
		echo "--bridged: there is no bridge $BRIDGE on this machine -- make one with your network's port in it (NetworkManager: nmcli connection add type bridge ifname $BRIDGE ...), or name yours with RENKU_NET_BRIDGE" >&2
		exit 1
	fi
	HELPER="${RENKU_BRIDGE_HELPER:-}"
	if [ -z "$HELPER" ]; then
		for HELPER in ${QEMU_DIR:+"$QEMU_DIR/libexec/qemu-bridge-helper"} \
				/usr/lib/qemu/qemu-bridge-helper /usr/libexec/qemu-bridge-helper \
				/usr/lib/qemu-bridge-helper /usr/local/libexec/qemu-bridge-helper; do
			[ -x "$HELPER" ] && break
			HELPER=""
		done
	fi
	if [ -z "$HELPER" ]; then
		echo "--bridged: QEMU's qemu-bridge-helper is not here -- it comes with QEMU (Debian/Ubuntu: qemu-system-common)" >&2
		exit 1
	fi
	# Debian and Ubuntu ship it without setuid or a capability: it cannot
	# make the tap device then ("failed to create tun device")
	if [ "$(id -u)" != 0 ] && [ ! -u "$HELPER" ] \
			&& ! { PATH="$PATH:/usr/sbin:/sbin" getcap "$HELPER" 2>/dev/null | grep -q cap_net_admin; }; then
		echo "--bridged: $HELPER may not make network devices -- allow it once: sudo setcap cap_net_admin+ep $HELPER" >&2
		exit 1
	fi
	if [ -r /etc/qemu/bridge.conf ]; then
		grep -Eq "^[[:space:]]*(include|allow[[:space:]]+($BRIDGE|all)[[:space:]]*$)" /etc/qemu/bridge.conf || {
			echo "--bridged: /etc/qemu/bridge.conf does not allow $BRIDGE -- add the line: allow $BRIDGE" >&2
			exit 1
		}
	elif [ ! -e /etc/qemu/bridge.conf ]; then
		echo "--bridged: no /etc/qemu/bridge.conf -- make it, with the line: allow $BRIDGE" >&2
		exit 1
	fi
	NET_ARGS+=(-netdev bridge,id=n1,br="$BRIDGE",helper="$HELPER" -device virtio-net-pci,netdev=n1)
	echo "bridged:  $BRIDGE, through qemu-bridge-helper (needs \"allow $BRIDGE\" in /etc/qemu/bridge.conf)"
elif [ "$BRIDGED" = "1" ]; then
	QMP="${RENKU_QMP:-/tmp/renku-arm64-bridged.qmp}"
	SERIAL="${RENKU_SERIAL:-$DIR/serial-bridged.log}"
	IFACE="${RENKU_NET_IFACE:-$(route -n get default 2>/dev/null | awk '/interface:/{print $2}')}"
	[ -n "$IFACE" ] || { echo "could not auto-detect the default network interface -- set RENKU_NET_IFACE=en0 (or similar) and retry" >&2; exit 1; }
	NET_ARGS+=(-netdev vmnet-bridged,id=n1,ifname="$IFACE" -device virtio-net-pci,netdev=n1)
	echo "bridged:  $IFACE (needs sudo -- vmnet-bridged has no entitlement to run unprivileged)"
	if [ "$(id -u)" != "0" ]; then
		RUNNER=(sudo)
	fi
fi

if [ "$LIVE" = "0" ] && pgrep -f "qemu-system-aarch64.*$DISK" >/dev/null 2>&1; then
	echo "already running against $DISK -- two QEMU instances on the same disk will corrupt it" >&2
	exit 1
fi
if [ "$LIVE" = "1" ] && pgrep -f "qemu-system-aarch64.*$LIVE_OVERLAY" >/dev/null 2>&1; then
	echo "a --live session is already running against the same overlay -- two instances on it will corrupt it" >&2
	exit 1
fi

# --live boots the ISO alone (no disk at all, see MEDIA below) -- nothing
# here needs $DISK to exist.
if [ "$LIVE" = "0" ] && [ ! -f "$DISK" ]; then
	[ "$INSTALL" = "1" ] || echo "no disk yet at $DISK -- creating an empty one, but it has no OS on it; run with --install first" >&2
	# A pre-partitioned template (MBR + an empty BFS data partition, same
	# layout and sizes as $ISO's own anyboot MBR, with the EFI System
	# Partition copied verbatim from it too) skips DriveSetup entirely:
	# Installer finds a ready BFS target the moment it opens, rather than
	# "No suitable partition found" over an unpartitioned raw file. Falls
	# back to the old empty-raw-file behavior if the template is missing
	# (building this port from source without it) -- Installer then needs
	# DriveSetup run by hand first, same as always.
	TEMPLATE="${RENKU_DISK_TEMPLATE:-$DIR/arm64-patch/renku-arm64-template-disk.qcow2}"
	if [ -f "$TEMPLATE" ]; then
		qemu-img convert -f qcow2 -O raw "$TEMPLATE" "$DISK"
	else
		qemu-img create -f raw "$DISK" 16G
	fi
fi

FW="${RENKU_FIRMWARE:-}"
for c in ${QEMU_DIR:+"$QEMU_DIR/share/qemu/edk2-aarch64-code.fd"} \
         /opt/homebrew/share/qemu/edk2-aarch64-code.fd \
         /usr/local/share/qemu/edk2-aarch64-code.fd \
         /usr/share/qemu/edk2-aarch64-code.fd \
         /usr/share/qemu-efi-aarch64/QEMU_EFI.fd \
         /usr/share/AAVMF/AAVMF_CODE.fd \
         /usr/share/edk2/aarch64/QEMU_EFI.fd \
         /usr/share/edk2-armvirt/aarch64/QEMU_EFI.fd \
         /usr/share/qemu/aavmf-aarch64-code.bin; do
	[ -z "$FW" ] && [ -f "$c" ] && FW="$c"
done
if [ -z "$FW" ] && [ "$OS" != "Darwin" ]; then
	echo "no aarch64 EFI firmware found -- install it: $(linux_install_hint) (or give its path as RENKU_FIRMWARE)" >&2
	exit 1
fi
[ -n "$FW" ] || { echo "no aarch64 EFI firmware found (brew install qemu; on Linux, apt install qemu-efi-aarch64)" >&2; exit 1; }

ACCEL=tcg; CPU=max
MACHINE=virt
if [ "$FORCE_TCG" = "0" ] && [ "$OS" = "Darwin" ] && [ "$(uname -m)" = "arm64" ] \
   && qemu-system-aarch64 -accel help 2>/dev/null | grep -q hvf; then
	ACCEL=hvf; CPU=host
elif [ "$FORCE_TCG" = "0" ] && [ "$OS" = "Linux" ] && [ "$(uname -m)" = "aarch64" ] \
   && [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
	ACCEL=kvm; CPU=host
	# the host's own interrupt controller: GICv2 on a Pi 5, GICv3 on a
	# server (one without GICv2 emulation cannot give a guest that)
	MACHINE="virt,gic-version=${RENKU_GIC:-host}"
elif [ "$FORCE_TCG" = "0" ] && [ "$OS" = "Linux" ]; then
	if [ "$(uname -m)" != "aarch64" ]; then
		echo "accel:    emulation (TCG): this is not an arm64 machine ($(uname -m)) -- several times slower" >&2
	elif [ ! -e /dev/kvm ]; then
		echo "accel:    emulation (TCG): no /dev/kvm (KVM off in this kernel or this VM) -- several times slower" >&2
	else
		echo "accel:    emulation (TCG): /dev/kvm is not this user's -- sudo usermod -aG kvm $(id -un), then log in again" >&2
	fi
fi

MEDIA=()
# The disk RenkuOS boots from is a virtio-blk device (RENKU_BOOT_BUS=virtio,
# the default), on an I/O thread of its own. USB mass storage, what it used
# to be, takes one command at a time through QEMU's xHCI emulation: reading
# the boot volume 4 KiB at a time ran at 28 MB/s. RENKU_BOOT_BUS=usb goes
# back to it.
RENKU_BOOT_BUS="${RENKU_BOOT_BUS:-virtio}"
case "$RENKU_BOOT_BUS" in
	virtio|usb) ;;
	*) echo "RENKU_BOOT_BUS is virtio or usb, not $RENKU_BOOT_BUS" >&2; exit 2 ;;
esac
IOTHREADS=()
# boot_disk <drive options> <id>: the -drive and -device for the boot disk
boot_disk() {
	if [ "$RENKU_BOOT_BUS" = "virtio" ]; then
		[ "${#IOTHREADS[@]}" -gt 0 ] || IOTHREADS=(-object iothread,id=io0)
		# Modern only: a legacy device has I/O ports, which a guest from
		# before arm64-patch 0051 reads as port 0 (virtio_net's).
		# bootindex=0: the firmware boots it before anything on USB.
		MEDIA+=(-drive "$1",if=none,id="$2"
		        -device virtio-blk-pci,drive="$2",disable-legacy=on,iothread=io0,bootindex=0)
	else
		MEDIA+=(-drive "$1",if=none,id="$2" -device usb-storage,bus=usb.0,drive="$2")
	fi
}
if [ "$LIVE" = "1" ]; then
	if [ ! -f "$ISO" ]; then
		echo "live medium not found: $ISO -- build it with RENKU_LIVE_BUILD=1 ./build-renku-arm64-iso.sh renku-arm64-live.iso" >&2
		exit 1
	fi
	# No separate disk: the live medium has no Installer on it (see
	# arm64-patch's 0043) and is never installed from, only booted -- same
	# qcow2-overlay-over-the-ISO trick as --install, minus the second
	# controller and disk a real install would need. Unlike --install's own
	# overlay below (genuinely scratch -- the real install target is
	# $DISK, a separate file), this overlay is the only writable storage
	# the live session has at all, so it is kept across runs rather than
	# recreated every time: wiping it on every launch would silently discard
	# anything the guest wrote (R Chromium's profile, saved files, ...).
	# Delete it by hand to go back to a pristine live session.
	#
	# The overlay is larger than the ISO (LIVE_DISK_GB, 16 by default): the
	# space past the image costs nothing until written, and on its first
	# login the guest moves the EFI partition to the end and grows /boot
	# into the rest (arm64-patch's 0046). An overlay made before this was
	# exactly the ISO's size; it is enlarged in place.
	ISO_OVERLAY="$LIVE_OVERLAY"
	LIVE_DISK_GB="${LIVE_DISK_GB:-16}"
	if [ ! -f "$ISO_OVERLAY" ]; then
		qemu-img create -f qcow2 -F raw -b "$ISO" "$ISO_OVERLAY" "${LIVE_DISK_GB}G" >/dev/null \
			|| { echo "could not create a qcow2 overlay for $ISO" >&2; exit 1; }
	else
		have="$(qemu-img info "$ISO_OVERLAY" | sed -n 's/^virtual size: .*(\([0-9]*\) bytes)$/\1/p')"
		if [ -n "$have" ] && [ "$have" -lt $((LIVE_DISK_GB * 1024 * 1024 * 1024)) ]; then
			qemu-img resize -q "$ISO_OVERLAY" "${LIVE_DISK_GB}G" \
				|| echo "could not enlarge $ISO_OVERLAY to ${LIVE_DISK_GB}G" >&2
		fi
	fi
	# discard=unmap: a guest with arm64-patch 0076 passes `fstrim /boot` on,
	# and QEMU gives the space back to the Mac
	boot_disk "file=$ISO_OVERLAY,format=qcow2,discard=unmap" drv0
	echo "medium:   $ISO (live, writes persist in $ISO_OVERLAY -- delete it to reset)"
	if [ "$HOME_VOLUME" = "1" ] && [ ! -f "$HOME_DISK" ]; then
		# Empty, but for the marker that tells the guest it may make a
		# volume of it (arm64-patch 0048): nothing else is ever initialized.
		marker="$RUN_DIR/home-marker"
		{ printf 'RENKUOS-HOME-BLANK'; head -c 494 /dev/zero; } > "$marker"
		if qemu-img create -q -f qcow2 "$HOME_DISK.tmp" "${RENKU_HOME_SIZE:-64G}" \
				&& qemu-io -f qcow2 -c "write -q -s $marker 0 512" "$HOME_DISK.tmp" >/dev/null \
				&& mv -f "$HOME_DISK.tmp" "$HOME_DISK"; then
			echo "home:     created $HOME_DISK"
			# RenkuOS's first start with this home folder: the Mac is told
			# when its desktop is up (the bridge, below)
			FIRST_RUN=1
		else
			rm -f "$HOME_DISK.tmp"
			echo "could not create $HOME_DISK (needs qemu-img and qemu-io) -- the home folder stays in the overlay" >&2
			HOME_VOLUME=0
			SNAPSHOT_IMAGES=("$BOOT_IMAGE")
		fi
	fi
	if [ "$HOME_VOLUME" = "1" ]; then
		# virtio-blk, modern only (a second USB disk with a file system hangs
		# the boot). Not legacy: before arm64-patch 0051 every legacy device's
		# I/O ports read as port 0 in the guest, so a legacy disk there would
		# be driven by virtio_net too; a modern-only one has no I/O ports.
		# On the boot disk's I/O thread when that is virtio-blk too
		[ "$RENKU_BOOT_BUS" = "virtio" ] && home_io=",iothread=io0" || home_io=""
		MEDIA+=(-drive file="$HOME_DISK",if=none,id=home,format=qcow2,discard=unmap
		        -device virtio-blk-pci,drive=home,disable-legacy=on$home_io)
		echo "home:     $HOME_DISK (the home folder, kept when the ISO changes)"
	fi
elif [ "$INSTALL" = "1" ]; then
	if [ ! -f "$ISO" ]; then
		echo "installer medium not found: $ISO -- building it now (this can take a while)" >&2
		"$DIR/build-renku-arm64-iso.sh"
	fi
	# ISO first (boots), target disk on its own controller.
	#
	# The ISO is never attached directly: a qcow2 overlay backed by it
	# means every write the guest makes lands in the overlay, and the ISO
	# itself is only ever opened for reading, straight from qcow2's own
	# backing-file semantics -- no `readonly=on` needed, and unlike that
	# flag, this does not stop the guest from writing to the anyboot
	# image's own live-session area, which it does use (RenkuOS's anyboot
	# image carries a writable area for things like syslog during a live
	# session; `readonly=on` on the raw ISO, tried first, blocked that
	# outright and turned an ordinary write into a BFS "last transaction
	# still open" kernel panic -- confirmed via the exact "Read-only file
	# system" / "could not write back" lines the panic logged just before
	# it, on a session that had been live for several minutes). The
	# overlay is recreated fresh on every launch -- it is scratch for this
	# one live/install session, not something that needs to survive a
	# restart (unlike $DISK, the actual install target).
	ISO_OVERLAY="$(dirname "$DISK")/renku-arm64-iso-overlay.qcow2"
	rm -f "$ISO_OVERLAY"
	qemu-img create -f qcow2 -F raw -b "$ISO" "$ISO_OVERLAY" >/dev/null \
		|| { echo "could not create a qcow2 overlay for $ISO" >&2; exit 1; }
	MEDIA=(-drive file="$ISO_OVERLAY",if=none,id=drv0,format=qcow2
	       -device usb-storage,bus=usb.0,drive=drv0
	       -device qemu-xhci,id=usb2
	       -drive file="$DISK",if=none,id=drv1,format=raw
	       -device usb-storage,bus=usb2.0,drive=drv1)
	echo "medium:   $ISO (via a throwaway qcow2 overlay)"
else
	boot_disk "file=$DISK,format=raw" drv0
fi

# What Time Machine need not back up (see tm_exclude).
tm_exclude "$ISO"
[ "$INSTALL" = "1" ] && tm_exclude "$ISO_OVERLAY"
[ "$LIVE" = "1" ] && [ "$HOME_VOLUME" = "1" ] && tm_exclude "$ISO_OVERLAY"
for image in "${SNAPSHOT_IMAGES[@]}"; do
	tm_exclude "$image.clean" "$image.before-restore"
done

# The guest's screen: the Mac's main display, in pixels, unless overridden.
RES="${RENKU_RES:-}"
if [ -z "$RES" ] && command -v system_profiler >/dev/null 2>&1; then
	RES="$(system_profiler SPDisplaysDataType 2>/dev/null \
		| awk '/Resolution:/ { print $2 "x" $4; exit }' || true)"
fi
# Linux: the primary output's mode (xrandr; XWayland's under Wayland), else
# the first connected panel's preferred mode, else Full HD
if [ -z "$RES" ] && [ "$OS" != "Darwin" ]; then
	if [ -n "${DISPLAY:-}" ] && command -v xrandr >/dev/null 2>&1; then
		RES="$(xrandr --current 2>/dev/null | awk '
			/ connected/ { for (i = 3; i <= NF; i++) if ($i ~ /^[0-9]+x[0-9]+\+/) { split($i, m, "+");
				if ($3 == "primary") { print m[1]; found = 1; exit } else if (!first) first = m[1] } }
			END { if (!found && first) print first }' || true)"
		[ -n "$RES" ] || RES="$(xrandr --current 2>/dev/null | sed -n 's/.*current \([0-9]*\) x \([0-9]*\),.*/\1x\2/p' | head -1)"
	fi
	if [ -z "$RES" ]; then
		for c in /sys/class/drm/card*-*; do
			[ "$(cat "$c/status" 2>/dev/null)" = connected ] || continue
			RES="$(head -1 "$c/modes" 2>/dev/null || true)"
			[ -n "$RES" ] && break
		done
	fi
	case "$RES" in
		[0-9]*x[0-9]*) RES="${RES%%[!0-9x]*}" ;;
		*) RES=1920x1080 ;;
	esac
fi
case "$RES" in
	[0-9]*x[0-9]*) ;;
	*) RES=2560x1600 ;;
esac
GPU=(-device virtio-gpu-pci,xres="${RES%x*}",yres="${RES#*x}")
# virgl: a second device, for 3D alone. The screen stays on the first one, in
# 2D: a guest that negotiates virgl on a device shows that device's screen
# through a GL texture, which QMP screendump, seamless and the dylib's damage
# rectangles cannot see. QEMU's window shows the first console, and the
# guest's app_server takes the first device (the lower PCI slot; a guest with
# arm64-patch 0114 also refuses a 3D device's screen next to a 2D one).
[ "$GPU_MODE" = virgl ] && GPU+=(-device virtio-gpu-gl-pci,xres=640,yres=480,edid=off)
# What full screen offers the guest (with the notch dylib): the panel times
# RENKU_GUEST_SCALE each way, 1 by default -- the panel's own 2560x1664.
# RenkuOS chooses its UI scale from the pixel density (R Retina, UI scale
# Automatic: 2x at 224 dpi). A scale of 2 needs a virtio_gpu frame buffer
# larger than R Retina's 5120x2880.
GUEST_SCALE="${RENKU_GUEST_SCALE:-1}"
GUEST_FULL="$(( ${RES%x*} * GUEST_SCALE ))x$(( ${RES#*x} * GUEST_SCALE ))"

# The serial console goes to $SERIAL. RENKU_SERIAL_INPUT, a socket path,
# also takes what is written to it as the console's input -- the kernel
# debugger's, which reads the serial port (tests/kdl-dump.py).
SERIAL_ARGS=(-serial file:"$SERIAL")
if [ -n "${RENKU_SERIAL_INPUT:-}" ]; then
	rm -f "$RENKU_SERIAL_INPUT"
	SERIAL_ARGS=(-chardev "socket,id=serial0,path=$RENKU_SERIAL_INPUT,server=on,wait=off,logfile=$SERIAL"
		-serial chardev:serial0)
fi

ENV_ARGS=()
if [ "$HEADLESS" = "1" ]; then
	DISPLAY_ARGS=(-display none "${GPU[@]}" "${SERIAL_ARGS[@]}")
	[ "$GPU_MODE" = virgl ] && DISPLAY_ARGS=(-display egl-headless,rendernode="$RENDER_NODE" "${GPU[@]}" "${SERIAL_ARGS[@]}")
	[ -n "${RENKU_VNC:-}" ] && DISPLAY_ARGS+=(-vnc "$RENKU_VNC")
	# Memory the guest gives back (0061) leaves QEMU's footprint on macOS
	# only through the dylib's madvise (see "virtio-balloon" below): loaded
	# without a window for that alone.
	# (the clipboard too: see "Clipboard" above)
	if [ "$OS" = "Darwin" ] && { [ "${RENKU_BALLOON:-1}" = "1" ] || [ -n "$CLIP_PORT" ]; }; then
		NOTCH="$DIR/tools/qemu-notch/libqemu-notch.dylib"
		{ [ -f "$NOTCH" ] && [ ! "$DIR/tools/qemu-notch/qemu-notch.m" -nt "$NOTCH" ]; } \
			|| "$DIR/tools/qemu-notch/build.sh" >/dev/null 2>&1 || true
		[ -f "$NOTCH" ] && ENV_ARGS=(env DYLD_INSERT_LIBRARIES="$NOTCH" QEMU_NOTCH_HEADLESS=1)
	fi
elif [ "$OS" != "Darwin" ]; then
	# Linux (see "Linux" above): QEMU's own window, scaled to fit; the guest
	# follows its size. Its close button is off: QEMU would quit at once,
	# the guest's writes unflushed (AGENTS.md).
	LINUX_DISPLAY="$LINUX_UI,window-close=off"
	[ "$LINUX_UI" = gtk ] && LINUX_DISPLAY="$LINUX_DISPLAY,zoom-to-fit=on,grab-on-hover=off"
	[ "$FULLSCREEN" = "1" ] && LINUX_DISPLAY="$LINUX_DISPLAY,full-screen=on"
	[ "$GPU_MODE" = virgl ] && LINUX_DISPLAY="$LINUX_DISPLAY,gl=on"
	DISPLAY_ARGS=(-display "$LINUX_DISPLAY" "${GPU[@]}" "${SERIAL_ARGS[@]}")
	[ -n "${RENKU_VNC:-}" ] && DISPLAY_ARGS+=(-vnc "$RENKU_VNC")
	echo "window:   QEMU's $LINUX_UI window$([ "$FULLSCREEN" = 1 ] && echo ", full screen (Ctrl-Alt-F leaves it; --window starts in a window)"); its close button is off -- shut RenkuOS down from its Deskbar, or Ctrl-C here"
	echo "mac only: the notch's full screen, seamless, drag and drop and smooth scrolling need the Mac's dylib -- off here"
else
	# zoom-interpolation: the guest is scaled into the window's backing store
	# (2940x1912 on a 2560x1664 panel set to "looks like 1470x956"), and
	# QEMU's default nearest-neighbour scaling dithers; smooth it instead
	COCOA=cocoa,zoom-to-fit=on,zoom-interpolation=on
	[ "$FULLSCREEN" = "1" ] && COCOA="$COCOA,full-screen=on"
	[ "$GPU_MODE" = virgl ] && COCOA="$COCOA,gl=$GPU_GL"
	# (tests/window-e2e.sh: a QEMU that cannot open its OpenGL display, as
	# QEMU quits then -- here at its command line)
	[ "$GPU_MODE" = virgl ] && [ "${RENKU_GPU_TEST_FAIL:-}" = gl ] && COCOA="$COCOA,gl=none-such"
	# Command works as on the Mac: QEMU hands the guest Command as Alt,
	# RenkuOS's shortcut key (Cmd-C copies, Cmd-Q quits the app in front),
	# and Option as the Windows key. Without it Command reached the guest as
	# the Windows key, which shortcuts ignore. RENKU_SWAP_CMD=0 keeps QEMU's
	# own mapping; a QEMU from before 7.1 has no such option (asked without
	# opening a window: an unknown option fails before the machine does).
	if [ "${RENKU_SWAP_CMD:-1}" = "1" ] \
		&& ! qemu-system-aarch64 -display cocoa,swap-opt-cmd=on -M none-such 2>&1 \
			| grep -q "swap-opt-cmd"; then
		COCOA="$COCOA,swap-opt-cmd=on"
	fi
	DISPLAY_ARGS=(-display "$COCOA" "${GPU[@]}" "${SERIAL_ARGS[@]}")
	# The dylib also turns quitting QEMU's window into a clean shutdown (see
	# "Shutting down" above), so it is loaded with RENKU_NOTCH=0 too, its
	# full-screen part then switched off.
	NOTCH="$DIR/tools/qemu-notch/libqemu-notch.dylib"
	# (built again when qemu-notch.m is newer: a git pull brings new code)
	{ [ -f "$NOTCH" ] && [ ! "$DIR/tools/qemu-notch/qemu-notch.m" -nt "$NOTCH" ]; } \
		|| "$DIR/tools/qemu-notch/build.sh" >/dev/null \
		|| echo "could not build $NOTCH -- full screen will stop below the notch, and closing the window quits QEMU without a clean shutdown" >&2
	if [ -f "$NOTCH" ] && [ "${RENKU_NOTCH:-1}" != "1" ]; then
		ENV_ARGS=(env DYLD_INSERT_LIBRARIES="$NOTCH" QEMU_NOTCH_DISABLE=1 QEMU_GRACEFUL_QMP="$QMP")
	fi
	if [ "${RENKU_NOTCH:-1}" = "1" ]; then
		[ -f "$NOTCH" ] && ENV_ARGS=(env DYLD_INSERT_LIBRARIES="$NOTCH" QEMU_NOTCH_SIZE="$GUEST_FULL" QEMU_GRACEFUL_QMP="$QMP")
		# full screen on another display proposes that one's resolution, as
		# long as it is the launcher's own choice (no RENKU_RES)
		[ -f "$NOTCH" ] && [ -z "${RENKU_RES:-}" ] \
			&& ENV_ARGS+=(QEMU_NOTCH_FOLLOW=1 QEMU_NOTCH_GUEST_SCALE="$GUEST_SCALE")
		# QEMU 11 sizes the guest as the view's points times the backing scale
		# (it used the points alone before), so the dylib proposes points there.
		QEMU_MAJOR="$(qemu-system-aarch64 --version 2>/dev/null | sed -n 's/.*version \([0-9]*\)\..*/\1/p' | head -1)"
		[ -f "$NOTCH" ] && [ "${QEMU_MAJOR:-0}" -ge 11 ] && ENV_ARGS+=(QEMU_NOTCH_POINTS=1)
		# full screen across every display (see "Full screen and the notch")
		[ -f "$NOTCH" ] && [ "${RENKU_DISPLAYS:-}" = "1" ] && ENV_ARGS+=(QEMU_NOTCH_DISPLAYS=1)
		# Hold the guest (-S) until full screen has offered the panel's size:
		# app_server picks the UI scale once, at boot, and a guest that booted
		# while QEMU was still a small window kept the largest scale. The
		# dylib sends "cont" over QMP once in full screen (or after 30 s).
		# (Not when resuming: that guest has long chosen its scale.)
		if [ -f "$NOTCH" ] && [ "$FULLSCREEN" = "1" ] && [ "$RESUMING" = "0" ]; then
			ENV_ARGS+=(QEMU_NOTCH_QMP="$QMP")
			HOLD_ARGS=(-S)
		fi
	fi
	# Quitting saves the session (see "Suspend and resume" above): the dylib
	# then stops the guest rather than pressing its power button, and leaves
	# this mark for qmp_events_loop to tell that STOP from any other.
	if [ "${#ENV_ARGS[@]}" -gt 0 ] && [ "$RESUME" = "1" ]; then
		ENV_ARGS+=(QEMU_SUSPEND_MARK="$RUN_DIR/suspend-asked")
	fi
	# Files dragged from the Finder onto the window are copied into the
	# RenkuOS folder window they were dropped on (renku_drop, arm64-patch
	# 0062), the Desktop when there is none or with an image from before
	# it, through the share (renku_webdavd), not the Mac's mount of it,
	# which the copy does not need. RENKU_DROP=0 turns it off.
	if [ "${#ENV_ARGS[@]}" -gt 0 ] && [ "${RENKU_DROP:-1}" = "1" ]; then
		ENV_ARGS+=(QEMU_DROP_URL="$SHARE_BASE/$SHARE_KEY/RenkuOS/Desktop/"
		           QEMU_DROP_STAGING_URL="$SHARE_BASE/$SHARE_KEY/RenkuOS/config/cache/renku-drops/")
	fi
	if [ "${#ENV_ARGS[@]}" -gt 0 ] && [ -n "$SCROLL_PORT" ]; then
		ENV_ARGS+=(QEMU_SCROLL_PORT="$SCROLL_PORT")
		[ -z "${RENKU_SCROLL_POINTS:-}" ] || ENV_ARGS+=(QEMU_SCROLL_POINTS="$RENKU_SCROLL_POINTS")
	fi
fi
if [ "${#ENV_ARGS[@]}" -gt 0 ] && [ -n "$SEAM_PORT" ]; then
	ENV_ARGS+=(QEMU_SEAMLESS_PORT="$SEAM_PORT" QEMU_SEAMLESS_QMP="$SEAM_QMP")
	case "${COCOA:-}" in *swap-opt-cmd=on*) ENV_ARGS+=(QEMU_SEAMLESS_SWAP_CMD=1) ;; esac
	[ "$SEAMLESS" = "1" ] && ENV_ARGS+=(QEMU_SEAMLESS=1)
	[ "${RENKU_SEAMLESS_MENUS:-1}" = "1" ] || ENV_ARGS+=(QEMU_SEAMLESS_MENUS=0)
	# (0095: a covered window's own pixels, asked of renku_windows)
	[ "${RENKU_SEAMLESS_PIXELS:-1}" = "1" ] || ENV_ARGS+=(QEMU_SEAMLESS_PIXELS=0)
	# RenkuOS turns light or dark with the Mac (arm64-patch 0094, through
	# renku_windows); RENKU_FOLLOW_MAC_APPEARANCE=0 leaves it to Screen.
	[ "${RENKU_FOLLOW_MAC_APPEARANCE:-1}" = "1" ] || ENV_ARGS+=(QEMU_FOLLOW_APPEARANCE=0)
fi
# (tests/window-e2e.sh: what a person would do with the window, over a socket)
if [ "${#ENV_ARGS[@]}" -gt 0 ] && [ -n "${RENKU_NOTCH_TEST:-}" ]; then
	ENV_ARGS+=(QEMU_NOTCH_TEST="$RENKU_NOTCH_TEST")
	[ -z "${RENKU_APPEARANCE_FORCE:-}" ] || ENV_ARGS+=(QEMU_APPEARANCE_FORCE="$RENKU_APPEARANCE_FORCE")
fi
if [ "${#ENV_ARGS[@]}" -gt 0 ] && [ -n "$CLIP_PORT" ]; then
	ENV_ARGS+=(QEMU_CLIPBOARD_PORT="$CLIP_PORT")
	[ -z "${RENKU_CLIPBOARD_PASTEBOARD:-}" ] || ENV_ARGS+=(QEMU_CLIPBOARD_PASTEBOARD="$RENKU_CLIPBOARD_PASTEBOARD")
	[ -z "${RENKU_CLIPBOARD_DIR:-}" ] || ENV_ARGS+=(QEMU_CLIPBOARD_DIR="$RENKU_CLIPBOARD_DIR")
	[ "${RENKU_INPUT_SOURCE:-1}" = "1" ] || ENV_ARGS+=(QEMU_INPUT_SOURCE=0)
fi

rm -f "$QMP"
[ "${#USB_ARGS[@]}" -gt 0 ] && echo "usb:      $RENKU_USB, handed to the guest"
if [ "$LIVE" = "0" ]; then echo "disk:     $DISK"; fi
echo "accel:    $ACCEL   cpu: $CPU"
echo "serial:   $SERIAL"
[ -z "$FORWARDS" ] || echo "forward:  $FORWARDS"
echo "qmp:      $QMP"
echo "screen:   $RES"
[ -z "$QEMU_DIR" ] || echo "qemu:     $QEMU_DIR ($(qemu-system-aarch64 --version 2>/dev/null | head -1))"
[ "$GPU_MODE" = 2d ] || echo "gpu:      virgl ($([ "$OS" = Darwin ] && echo "cocoa, gl=$GPU_GL" || { [ "$HEADLESS" = 0 ] && echo "$LINUX_UI, gl=on"; } || echo "egl-headless, $RENDER_NODE"))"
[ -z "$MAC_FOLDER" ] || echo "folder:   $MAC_FOLDER, /Mac in RenkuOS${MAC_FOLDER_VIA:+ ($MAC_FOLDER_VIA)}"
[ -z "$NINEP_FOLDER" ] || echo "folder:   $NINEP_FOLDER, /$NINEP_TAG in RenkuOS (virtio-9p)"

AUDIO="${RENKU_AUDIO:-coreaudio}"
[ "$OS" = "Darwin" ] || AUDIO="${RENKU_AUDIO:-none}"
# Linux with a window: the desktop's sound server, as QEMU has it
if [ "$OS" != "Darwin" ] && [ -z "${RENKU_AUDIO:-}" ] && [ "$HEADLESS" = "0" ]; then
	audiodevs="$(qemu-system-aarch64 -audiodev help 2>/dev/null || true)"
	for a in pipewire pa alsa; do
		if printf '%s\n' "$audiodevs" | grep -qx "$a"; then
			case "$a" in
				pipewire) [ -S "${XDG_RUNTIME_DIR:-/nonexistent}/pipewire-0" ] || continue ;;
				pa) [ -S "${XDG_RUNTIME_DIR:-/nonexistent}/pulse/native" ] || continue ;;
			esac
			AUDIO="$a"
			break
		fi
	done
	echo "audio:    $AUDIO"
fi

QEMU_BIN="$(command -v qemu-system-aarch64)"
[ -n "$QEMU_BIN" ] || { echo "qemu-system-aarch64 not found in PATH" >&2; exit 1; }

# The microphone (see "RENKU_MIC" above): only with CoreAudio, and only
# when macOS already lets the Terminal use it.
if [ "$OS" = "Darwin" ] && [ "$AUDIO" = "coreaudio" ] && [ "${RENKU_MIC:-auto}" != "0" ]; then
	MIC_STATUS="$DIR/tools/qemu-notch/mic-status"
	if [ ! -x "$MIC_STATUS" ] && [ -f "$MIC_STATUS.m" ]; then
		"$DIR/tools/qemu-notch/build.sh" >/dev/null 2>&1 || true
	fi
	mic="$("$MIC_STATUS" 2>/dev/null || echo unknown)"
	if [ "$mic" = "authorized" ]; then
		HDA_CODEC="hda-duplex"
		echo "audio:    speakers and microphone"
	elif [ "${RENKU_MIC:-auto}" = "1" ] && [ "$mic" = "undetermined" ]; then
		echo "audio:    asking macOS for the microphone; quit and launch again once it is allowed" >&2
		"$MIC_STATUS" --ask >/dev/null 2>&1 || true
	elif [ "${RENKU_MIC:-auto}" = "1" ]; then
		echo "audio:    no microphone: macOS says $mic for the Terminal (System Settings > Privacy & Security > Microphone)" >&2
	fi
elif [ "$AUDIO" != "coreaudio" ] && [ "${RENKU_MIC:-auto}" = "1" ]; then
	HDA_CODEC="hda-duplex"
fi

# The sound device (see "RENKU_AUDIO_DEVICE" above). virtio-sound has one
# output stream, and an input stream only where HDA would get line-in.
case "${RENKU_AUDIO_DEVICE:-hda}" in
	virtio)
		VSND_STREAMS=1
		[ "$HDA_CODEC" = "hda-duplex" ] && VSND_STREAMS=2
		SOUND_ARGS=(-device virtio-sound-pci,audiodev=snd0,streams="$VSND_STREAMS",disable-legacy=on)
		echo "audio:    virtio-sound, $VSND_STREAMS stream(s)" ;;
	*)
		SOUND_ARGS=(-device intel-hda -device "$HDA_CODEC",audiodev=snd0) ;;
esac


# The firmware waited 5 s for a key before starting the boot loader --
# half of a boot under hvf. QEMU's boot-menu-wait (in ms) replaces that
# wait; RENKU_FW_WAIT=5000 brings it back, for reaching the firmware's
# menu with Esc.
qemu_args_for() {
	# $1 = vCPU count for this attempt
	printf '%s\n' \
		-M "$MACHINE" -cpu "$CPU" -accel "$ACCEL" -smp "$1" -m "${RENKU_MEM:-8192}" \
		-bios "$FW" -boot menu=on,splash-time="${RENKU_FW_WAIT:-0}" \
		-device qemu-xhci,id=usb
	if [ "${#IOTHREADS[@]}" -gt 0 ]; then
		printf '%s\n' "${IOTHREADS[@]}"
	fi
	printf '%s\n' "${MEDIA[@]}"
	printf '%s\n' \
		-device usb-kbd,bus=usb.0 \
		-device usb-tablet,bus=usb.0
	printf '%s\n' "${NET_ARGS[@]}"
	# folders of the host over virtio-9p (0119): RENKU_MAC_FOLDER_9P,
	# RENKU_9P_FOLDER
	if [ "${#NINEP_ARGS[@]}" -gt 0 ]; then
		printf '%s\n' "${NINEP_ARGS[@]}"
	fi
	# SPICE's agent and WebDAV ports (arm64-patch 0083, 0085, 0086) on UNIX
	# sockets in RENKU_AGENT_SOCKETS (agent.sock, webdav.sock), as UTM or a
	# SPICE client would give them: for tests/vm-agent.sh, which plays the
	# client. Not for everyday use: the launcher shares the clipboard and a
	# folder itself.
	if [ -n "${RENKU_AGENT_SOCKETS:-}" ]; then
		printf '%s\n' -device virtio-serial-pci,id=vser \
			-chardev socket,id=vdagent,path="$RENKU_AGENT_SOCKETS/agent.sock",server=on,wait=off \
			-device virtserialport,bus=vser.0,chardev=vdagent,name=com.redhat.spice.0 \
			-chardev socket,id=vdwebdav,path="$RENKU_AGENT_SOCKETS/webdav.sock",server=on,wait=off \
			-device virtserialport,bus=vser.0,chardev=vdwebdav,name=org.spice-space.webdav.0
	fi
	# Memory back to the Mac (arm64-patch 0061): RenkuOS reports the memory
	# it has no use for through a virtio balloon, and QEMU lets go of it --
	# for good on a Mac only with the dylib (see "Memory RenkuOS gives back"
	# in tools/qemu-notch/qemu-notch.m). Without it, a VM that once used 6 GB
	# kept 6 GB of the Mac's memory until it quit. disable-legacy: no I/O BAR
	# (an image from before 0051 gets one virtio device wrong with another),
	# and an image without 0061 leaves the device alone. RENKU_BALLOON=0
	# leaves it out.
	if [ "${RENKU_BALLOON:-1}" = "1" ]; then
		printf '%s\n' -device virtio-balloon-pci,id=balloon0,free-page-reporting=on,disable-legacy=on
	fi
	if [ "${#USB_ARGS[@]}" -gt 0 ]; then
		printf '%s\n' "${USB_ARGS[@]}"
	fi
	printf '%s\n' -audiodev "$AUDIO",id=snd0 "${SOUND_ARGS[@]}"
	printf '%s\n' \
		-qmp unix:"$QMP",server,nowait \
		-qmp unix:"$EVENTS",server,nowait
	if [ -n "$SEAM_QMP" ]; then
		printf '%s\n' -qmp unix:"$SEAM_QMP",server,nowait
	fi
	printf '%s\n' "${DISPLAY_ARGS[@]}"
	if [ -n "${HOLD_ARGS+set}" ] && [ "${#HOLD_ARGS[@]}" -gt 0 ]; then
		printf '%s\n' "${HOLD_ARGS[@]}"
	fi
	# $2 = resume: the memory and devices come from the saved session
	[ "${2:-}" = "resume" ] && printf '%s\n' -incoming defer
	return 0
}

# QEMU in a process group of its own: Ctrl-C in this terminal goes to the
# terminal's foreground group, and QEMU quits on SIGINT without asking the
# guest -- the very thing "Shutting down" above is there to avoid. This
# script gets it instead and shuts the guest down. (perl only because macOS
# has no setsid(1); without it, QEMU stays in this group as before.)
OWN_GROUP=()
command -v perl >/dev/null 2>&1 \
	&& OWN_GROUP=(perl -e 'setpgrp(0, 0); exec { $ARGV[0] } @ARGV or die "exec $ARGV[0]: $!\n"' --)

# --bridged runs QEMU through sudo, and a process outside the terminal's
# foreground group cannot ask for a password: ask now.
if [ "${#RUNNER[@]}" -gt 0 ] && [ "${#OWN_GROUP[@]}" -gt 0 ]; then
	sudo -v || exit 1
fi

# Sends one QMP command ("quit", "system_powerdown", ...). nc -w rather than
# timeout(1), which macOS does not have.
qmp() {
	{ printf '{"execute":"qmp_capabilities"}\n{"execute":"%s"}\n' "$1"; sleep 1; } \
		| nc -w 3 -U "$QMP" >/dev/null 2>&1 || true
}

# One QMP command, given as JSON; prints QEMU's answer to it (one line).
qmp_ask() {
	perl -MIO::Socket::UNIX -e '
		alarm 30;
		my $s = IO::Socket::UNIX->new(Peer => $ARGV[0]) or exit 1;
		$s->autoflush(1);
		<$s>;
		print $s qq({"execute":"qmp_capabilities"}\n);
		while (my $l = <$s>) { last if $l =~ /^\{"return"/ }
		print $s "$ARGV[1]\n";
		while (my $l = <$s>) { next if $l =~ /"event"/; print $l; last }
	' "$QMP" "$1" 2>/dev/null
}

# A string as JSON (a path with quotes or backslashes in it)
json_string() {
	perl -MJSON::PP -e 'print JSON::PP->new->allow_nonref->encode($ARGV[0])' "$1"
}

# Waits for the migration (save or restore) under way to end: 0 when it
# completed. Gives up after $1 seconds.
migration_done() {
	local i answer
	for ((i = 0; i < $1 * 4; i++)); do
		answer="$(qmp_ask '{"execute":"query-migrate"}')"
		case "$answer" in
			*'"status": "completed"'*|*'"status":"completed"'*) return 0 ;;
			*'"status": "failed"'*|*'"status":"failed"'*|*'"status": "cancelled"'*|*'"status":"cancelled"'*)
				echo "resume:   $answer" | head -c 400 >&2; echo >&2; return 1 ;;
		esac
		sleep 0.25
	done
	return 1
}

MAPPED_RAM='{"execute":"migrate-set-capabilities","arguments":{"capabilities":[{"capability":"mapped-ram","state":true}]}}'

# A path for a shell command of QEMU's exec: migration, in single quotes
shell_quote() {
	printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

# Saves the session and quits QEMU (see "Suspend and resume" above): the
# guest is stopped, its memory and devices written to STATE.part (mapped-ram:
# a page at its own place in the file, pages never touched not at all), and
# QEMU quit -- which flushes the disks. after_exit makes it the saved
# session. A QEMU from before mapped-ram (9.0) writes it as a stream
# instead, through exec: (where "file:" is newer still); pages of zeros take
# a few bytes there too. 1 when it could not be saved; the guest then runs on.
suspend_guest() {
	local channel saved=""
	[ "$RESUME" = "1" ] || return 1
	mkdir "$RUN_DIR/suspending" 2>/dev/null || return 0
	echo "suspend:  saving RenkuOS's session to $STATE" 2>/dev/null || true
	rm -f "$STATE.part"
	channel="[{\"channel-type\":\"main\",\"addr\":{\"transport\":\"file\",\"filename\":$(json_string "$STATE.part"),\"offset\":0}}]"
	qmp_ask '{"execute":"stop"}' >/dev/null
	if qmp_ask "$MAPPED_RAM" | grep -q '"return"'; then
		qmp_ask "{\"execute\":\"migrate\",\"arguments\":{\"channels\":$channel}}" | grep -q '"return"' \
			&& migration_done 600 && saved=mapped-ram
	elif qmp_ask "{\"execute\":\"migrate\",\"arguments\":{\"uri\":$(json_string "exec:cat > $(shell_quote "$STATE.part")")}}" | grep -q '"return"' \
			&& migration_done 600; then
		saved=stream
	fi
	if [ -n "$saved" ]; then
		tm_exclude "$STATE.part"
		echo "$saved" > "$RUN_DIR/suspended"
		echo "$RESUME_SMP_NOW" > "$RUN_DIR/suspended-smp"
		qmp quit
		return 0
	fi
	echo "suspend:  could not save the session -- shutting RenkuOS down instead" >&2
	rm -f "$STATE.part"
	qmp_ask '{"execute":"cont"}' >/dev/null
	rmdir "$RUN_DIR/suspending" 2>/dev/null || true
	return 1
}

# Loads the saved session into a QEMU started with "-incoming defer"
# (launch_qemu ... resume); 0 once the guest runs on from where it was.
resume_guest() {
	local pid="$1" i channel
	for i in $(seq 1 100); do
		[ -S "$QMP" ] && break
		alive "$pid" || return 1
		sleep 0.1
	done
	if [ "$(sed -n 's/^format //p' "$STATE.info")" = stream ]; then
		qmp_ask "{\"execute\":\"migrate-incoming\",\"arguments\":{\"uri\":$(json_string "exec:cat $(shell_quote "$STATE")")}}" | grep -q '"return"' || return 1
	else
		channel="[{\"channel-type\":\"main\",\"addr\":{\"transport\":\"file\",\"filename\":$(json_string "$STATE"),\"offset\":0}}]"
		qmp_ask "$MAPPED_RAM" | grep -q '"return"' || return 1
		qmp_ask "{\"execute\":\"migrate-incoming\",\"arguments\":{\"channels\":$channel}}" | grep -q '"return"' || return 1
	fi
	migration_done 300 || return 1
	case "$(qmp_ask '{"execute":"query-status"}')" in
		*'"running": true'*|*'"running":true'*) ;;
		*) qmp_ask '{"execute":"cont"}' >/dev/null ;;
	esac
	return 0
}

# Launches qemu in the background (not exec'd -- the boot watchdog below
# needs this script's own process alive to watch serial.log and, if it
# must, kill and retry) and prints its PID.
# The serial console of the last RENKU_SERIAL_KEEP (5) attempts is kept as
# serial.log.1 (the one before this) to .5, with their QEMU command lines:
# a guest that crashed is often simply started again, and that boot used to
# overwrite the only log of the crash. A retry after a hung boot counts too.
keep_serial_log() {
	local keep="${RENKU_SERIAL_KEEP:-5}" i
	[ -f "$SERIAL" ] || return 0
	case "$keep" in ''|*[!0-9]*) keep=5 ;; esac
	if [ "$keep" -eq 0 ]; then
		rm -f "$SERIAL"
		return 0
	fi
	rm -f "$SERIAL.$keep" "$SERIAL.$keep.qemu-args"
	for ((i = keep - 1; i >= 1; i--)); do
		[ -f "$SERIAL.$i" ] && mv -f "$SERIAL.$i" "$SERIAL.$((i + 1))"
		[ -f "$SERIAL.$i.qemu-args" ] && mv -f "$SERIAL.$i.qemu-args" "$SERIAL.$((i + 1)).qemu-args"
	done
	mv -f "$SERIAL" "$SERIAL.1"
	[ -f "$SERIAL.qemu-args" ] && mv -f "$SERIAL.qemu-args" "$SERIAL.1.qemu-args"
	return 0
}

LAST_LAUNCH_PID=""
launch_qemu() {
	local args=() line
	while IFS= read -r line; do args+=("$line"); done < <(qemu_args_for "$1" "${2:-}")
	keep_serial_log
	rm -f "$SERIAL" "$EVENTS"
	printf '%s\n' "$QEMU_BIN" "${args[@]}" > "$SERIAL.qemu-args" 2>/dev/null || true
	"${OWN_GROUP[@]+"${OWN_GROUP[@]}"}" "${RUNNER[@]+"${RUNNER[@]}"}" \
		"${ENV_ARGS[@]+"${ENV_ARGS[@]}"}" "$QEMU_BIN" "${args[@]}" &
	LAST_LAUNCH_PID=$!
}

# A spurious-interrupt storm on the virtio network device's PCI IRQ is a
# known QEMU/hvf issue on this Mac (not this port's code: reproduces across
# every disk image, ISO, accelerator and device combination tried -- see
# AGENTS.md). Its serial-console signature is "Last message repeated" lines
# arriving back to back without the kernel boot log ever moving past them.
# Lower vCPU counts make the race far less likely to ever trigger, at the
# cost of a slower boot, so a hung attempt is retried once at -smp 2 and
# once more at -smp 1 before giving up. Returns 0 (hang) or 1 (looks fine,
# or the guest exited on its own -- a real shutdown, not this bug).
boot_watchdog() {
	local budget="$1" pid="$2"
	local elapsed=0 consecutive_repeats=0 stalled_checks=0 last_size=-1 cur_size last_line
	while [ "$elapsed" -lt "$budget" ]; do
		if ! alive "$pid"; then
			return 1
		fi
		# A shutdown that was asked for goes quiet on the serial console
		# too: that is not the hang (seen under TCG, where the boot window
		# is long enough to ask for one inside it).
		if [ -d "$RUN_DIR/shutdown-asked" ] || [ -d "$RUN_DIR/powerdown-pressed" ] \
				|| [ -d "$RUN_DIR/suspending" ]; then
			return 1
		fi
		# Booted: renku_mac, one of the desktop's jobs, answered the bridge
		# (below). The serial console can stay quiet from there on without
		# a register_domain line in it, and a desktop CI was already testing
		# over ssh was killed for it, its home disk left dirty.
		if [ -f "$RUN_DIR/desktop-up" ]; then
			return 1
		fi
		if [ -f "$SERIAL" ]; then
			cur_size="$(wc -c <"$SERIAL" 2>/dev/null || echo 0)"
			if [ "$cur_size" = "$last_size" ]; then
				stalled_checks=$((stalled_checks + 1))
			else
				stalled_checks=0
			fi
			last_size="$cur_size"
			last_line="$(tail -n 1 "$SERIAL" 2>/dev/null || true)"
			# Only while the log grows: a storm keeps adding these lines. A
			# message that just repeated a few times before the console went
			# quiet (an idle desktop) leaves the same last line too, and was
			# killed as a storm.
			case "$last_line" in
				"Last message repeated"*)
					if [ "$stalled_checks" = 0 ]; then
						consecutive_repeats=$((consecutive_repeats + 1))
					fi ;;
				*) consecutive_repeats=0 ;;
			esac
			if [ "$consecutive_repeats" -ge 4 ]; then
				return 0
			fi
			# Prolonged total silence further into boot than firmware/splash
			# would normally still be running is the same hang without the
			# storm (seen under some vCPU/GIC combinations) -- 20s of an
			# unmoving byte count, itself not checked before 20s in, so a
			# legitimately slow early stage is never mistaken for it. But
			# only up to the point the network stack comes up
			# (register_domain lines, well past the early driver-loading
			# window spurious interrupts show up in): once the system
			# reaches a usable desktop or an interactive installer, ordinary
			# GUI use produces no serial chatter at all while idle -- a user
			# reading the Welcome dialog, or this script's own QMP-driven
			# screendumps between clicks, both look exactly like "stalled"
			# to a byte count alone. A fixed elapsed-time cutoff was tried
			# first and confirmed NOT enough -- boot time to reach that
			# point varies, and GUI interaction can still be going on well
			# past any reasonable fixed bound. Confirmed happening before
			# this fix: a live GUI session sitting at Installer's main
			# dialog got killed and silently restarted from scratch by this
			# exact check, repeatedly, each time wiping out an in-progress
			# install.
			if [ "$elapsed" -ge $((20 * WATCHDOG_SCALE)) ] \
					&& [ "$stalled_checks" -ge $((20 * WATCHDOG_SCALE)) ] \
					&& ! grep -q "register_domain" "$SERIAL" 2>/dev/null; then
				return 0
			fi
		fi
		sleep 1
		elapsed=$((elapsed + 1))
	done
	return 1
}

# Watches for the rest of the session (not just the boot window above):
# a guest kernel panic drops into the kernel debugger (KDL), which answers
# nothing -- no mouse, no keyboard, no network -- and from the outside
# looks exactly like QEMU itself hanging. Confirmed happening on a disk
# left dirty by an earlier forced-kill of this same script (see AGENTS.md's
# "Shut the guest down properly" note): BFS remounted read-only, and the
# next write (syslog_daemon, in the case that was actually seen) panicked
# with "last transaction still open". Detecting it here turns a silently
# frozen window into a clean QMP quit plus a message that says why --
# this script can't fix a corrupted disk, but it can stop pretending
# nothing is wrong. Runs until $1 (the qemu PID) exits on its own.
panic_watchdog() {
	local pid="$1"
	trap '' HUP INT
	# (Only the kernel's: an application that crashes -- "debug_server:
	# Thread N of <app> entered the debugger" -- gets RenkuOS's own crash
	# dialog and leaves the rest running; quitting QEMU for it threw the
	# whole session away, unsaved.)
	while alive "$pid"; do
		# (the first line of the last 4 KB is cut: an application's crash
		# line, its "debug_server: " gone, read as the kernel's)
		if [ -f "$SERIAL" ] && tail -c 4096 "$SERIAL" 2>/dev/null | sed 1d \
				| grep -v '^debug_server: ' | grep -qE 'PANIC:|^kdebug>|entered the debugger'; then
			echo "PANIC: the guest's kernel crashed -- the serial log shows it, not QEMU hanging. Quitting cleanly instead of leaving an unresponsive window; the disk this VM boots from may be corrupted (see AGENTS.md's \"Shut the guest down properly\" note) and may need reinstalling." >&2
			qmp quit
			touch "$PANIC_MARKER"
			return
		fi
		sleep 3
	done
}

share_unmount() {
	mount | grep -qF " on $SHARE_MNT (" || return 0
	umount "$SHARE_MNT" 2>/dev/null || diskutil unmount force "$SHARE_MNT" >/dev/null 2>&1 || true
}

# HTTP status of a PROPFIND (depth 0) on a URL, 000 when nothing answers.
propfind_status() {
	curl -s -m 2 -o /dev/null -w '%{http_code}' -X PROPFIND -H 'Depth: 0' "$1" 2>/dev/null || true
}

# Mounts the guest's renku_webdavd whenever it answers and isn't mounted,
# for as long as QEMU runs: the guest may take a while to boot, a guest
# restart (0046's first-run one included) takes the server away and
# webdavfs, with no UI to ask, unmounts by itself -- so it is mounted again
# once the guest is back. A guest without 0047 never answers at all.
# The share is below this run's share key; a guest from before the keys
# serves its whole /boot at /RenkuOS/ instead, and that is mounted then.
share_mount_loop() {
	local pid="$1" said=0 url what
	trap '' HUP INT
	share_unmount   # left over from a run that never got to clean up
	mkdir -p "$SHARE_MNT"
	while alive "$pid"; do
		if ! mount | grep -qF " on $SHARE_MNT ("; then
			url=""
			if [ "$(propfind_status "$SHARE_BASE/$SHARE_KEY/RenkuOS/")" = 207 ]; then
				url="$SHARE_BASE/$SHARE_KEY/RenkuOS/"; what="home folder"
			elif [ "$(propfind_status "$SHARE_BASE/RenkuOS/")" = 207 ]; then
				url="$SHARE_BASE/RenkuOS/"; what="/boot (an image from before the share keys)"
			fi
			if [ -n "$url" ] && /sbin/mount_webdav -S -v RenkuOS "$url" "$SHARE_MNT" 2>/dev/null; then
				[ "$said" = 1 ] || echo "shared:   the guest's $what is mounted as RenkuOS (Finder > Locations)"
				said=1
			fi
		fi
		sleep 3
	done
}

# Asks the guest to shut down: renku_webdavd runs /bin/shutdown for a POST
# with this run's control key (passed to curl on stdin, never on its
# command line, where ps would show it). Retries for 15 s while nothing
# answers -- a guest still booting. Fails at once for a guest that answers
# without taking it: an image from before the shutdown request.
request_guest_shutdown() {
	local status i
	# RENKU_SHUTDOWN_REQUEST=0 leaves it to the power button alone (tests)
	[ "${RENKU_SHUTDOWN_REQUEST:-1}" = "1" ] || return 1
	for i in $(seq 1 15); do
		status="$(printf 'header = "Authorization: Bearer %s"\n' "$CONTROL_KEY" \
			| curl -s -m 3 -o /dev/null -w '%{http_code}' -K - -X POST \
				"$SHARE_BASE/.renku/shutdown" 2>/dev/null || true)"
		case "$status" in
			202) return 0 ;;
			000|"") sleep 1 ;;
			*) return 1 ;;
		esac
	done
	return 1
}

# Sets the guest's clock to the Mac's: it stands still while QEMU is paused
# or the Mac sleeps, and the guest reads QEMU's RTC only when it boots.
# renku_webdavd (0047) takes it with the control key, as it does the
# shutdown request; an image from before that answers 404, and nothing
# changes. Retries for a while when nothing answers: a guest just woken.
send_guest_time() {
	local status i
	for i in $(seq 1 10); do
		status="$(printf 'header = "Authorization: Bearer %s"\n' "$CONTROL_KEY" \
			| curl -s -m 3 -o /dev/null -w '%{http_code}' -K - -X POST \
				"$SHARE_BASE/.renku/time?s=$(date +%s)" 2>/dev/null || true)"
		case "$status" in
			204) echo "clock:    set the guest's clock to the Mac's ($1)" 2>/dev/null || true; return 0 ;;
			000|"") sleep 2 ;;
			*) return 1 ;;
		esac
	done
	return 1
}

# Whether the share's mount answers: an ls of it, given 10 s. One that
# never returns -- a mount the Mac's sleep left hanging -- is left behind.
share_mount_answers() {
	local pid i result="$RUN_DIR/share-ls"
	rm -f "$result"
	# not waited for: a process stuck on a dead mount may never end
	( ls "$SHARE_MNT" >/dev/null 2>&1; echo $? > "$result" ) &
	pid=$!
	disown "$pid" 2>/dev/null || true
	for i in $(seq 1 20); do
		[ -s "$result" ] && { [ "$(cat "$result")" = 0 ]; return; }
		sleep 0.5
	done
	kill -9 "$pid" 2>/dev/null || true
	return 1
}

# After the Mac wakes: a mount that no longer answers while the server
# itself does is unmounted, and share_mount_loop mounts it again. Only then:
# a busy guest can be slow to answer for a while, and unmounting under a
# copy in progress would break it.
share_check_after_wake() {
	mount | grep -qF " on $SHARE_MNT (" || return 0
	share_mount_answers && return 0
	[ "$(propfind_status "$SHARE_BASE/$SHARE_KEY/RenkuOS/")" = 207 ] \
		|| [ "$(propfind_status "$SHARE_BASE/RenkuOS/")" = 207 ] || return 0
	echo "shared:   the RenkuOS mount stopped answering after the Mac slept -- mounting it again" 2>/dev/null || true
	share_unmount
}

# Notices the Mac waking: a 15 s sleep that took much longer means the Mac
# (or QEMU) was asleep in between.
wake_loop() {
	local pid="$1" before after
	trap '' HUP INT
	while alive "$pid"; do
		before="$(date +%s)"
		sleep 15
		after="$(date +%s)"
		if [ $((after - before)) -gt 45 ]; then
			send_guest_time "the Mac woke up" || true
			[ "$SHARE" = "1" ] && share_check_after_wake
		fi
	done
}

# The Mac's memory pressure: 1 normal, 2 warning, 4 critical (macOS's
# levels); 1 when it cannot be told. On Linux from PSI: the share of the last
# 10 s some task waited for memory, over 10% a warning, over 40% critical.
mac_pressure() {
	local level=""
	if [ -n "${RENKU_PRESSURE_FILE:-}" ]; then
		level="$(cat "$RENKU_PRESSURE_FILE" 2>/dev/null)"
	elif [ "$OS" = "Darwin" ]; then
		level="$(sysctl -n kern.memorystatus_vm_pressure_level 2>/dev/null)"
	elif [ -r /proc/pressure/memory ]; then
		level="$(awk '/^some/ { split($2, a, "="); v = a[2] + 0;
			print (v > 40 ? 4 : (v > 10 ? 2 : 1)); exit }' /proc/pressure/memory)"
	fi
	case "$level" in 2|4) echo "$level" ;; *) echo 1 ;; esac
}

# Memory back to the Mac when it runs short (see the header). Every 10 s:
# the balloon's size (query-balloon) and RenkuOS's statistics (0073; an
# image without them has none, and is left alone). Only a balloon this loop
# set, or none, is changed.
pressure_loop() {
	local pid="$1" ram=$(( ${RENKU_MEM:-8192} * 1048576 )) mb=1048576
	local own="" from=0 calm=0 last=0 still=0 level answer actual avail floor target low high
	trap '' HUP INT
	sleep "${RENKU_PRESSURE_DELAY:-60}"
	qmp_ask '{"execute":"qom-set","arguments":{"path":"/machine/peripheral/balloon0","property":"guest-stats-polling-interval","value":5}}' >/dev/null
	while alive "$pid"; do
		sleep "${RENKU_PRESSURE_INTERVAL:-10}"
		[ -d "$RUN_DIR/suspending" ] && continue
		level="$(mac_pressure)"
		answer="$(qmp_ask '{"execute":"query-balloon"}')"
		actual="$(printf '%s' "$answer" | sed -nE 's/.*"actual": *([0-9]+).*/\1/p')"
		[ -n "$actual" ] || continue
		# someone else's balloon: theirs. Ours is on its way from where it
		# was to what this loop asked for, or there.
		if [ -n "$own" ]; then
			low=$(( (from < own ? from : own) - 64 * mb ))
			high=$(( (from > own ? from : own) + 64 * mb ))
			[ "$actual" -ge "$low" ] && [ "$actual" -le "$high" ] || { own=""; continue; }
			# still on its way (RenkuOS's statistics are from before it) --
			# unless it has stopped short: RenkuOS gives only what it can spare
			# (from where it is now, whatever comes next; and what this loop
			# asked for stays what tells ours from someone else's)
			if [ $(( actual > own ? actual - own : own - actual )) -gt $(( 64 * mb )) ]; then
				[ "$actual" = "$last" ] && still=$((still + 1)) || still=0
				last="$actual"
				[ "$still" -ge 3 ] || [ "$level" = 1 ] || continue
			fi
		elif [ "$actual" -lt "$ram" ]; then
			continue
		fi
		target=""
		if [ "$level" = 1 ]; then
			calm=$((calm + 1))
			# back, a step at a time, after a minute without pressure
			if [ -n "$own" ] && [ "$calm" -ge 6 ] && [ $((calm % 3)) -eq 0 ]; then
				target=$(( actual + 512 * mb > ram ? ram : actual + 512 * mb ))
			fi
		else
			calm=0
			answer="$(qmp_ask '{"execute":"qom-get","arguments":{"path":"/machine/peripheral/balloon0","property":"guest-stats"}}')"
			avail="$(printf '%s' "$answer" | sed -nE 's/.*"stat-available-memory": *([0-9]+).*/\1/p')"
			# none until RenkuOS sent them (each 2^64-1 until then, and from
			# an image without 0073)
			case "$answer" in *'"last-update": 0'*) avail="" ;; esac
			[ -n "$avail" ] && [ "${#avail}" -le 15 ] && [ "$avail" -lt "$ram" ] || continue
			[ "$level" = 4 ] && floor=$(( 512 * mb )) || floor=$(( 1024 * mb ))
			if [ "$avail" -gt $(( floor + 128 * mb )) ]; then
				target=$(( actual - (avail - floor) ))
			elif [ -n "$own" ] && [ "$avail" -lt $(( floor - 128 * mb )) ]; then
				# RenkuOS needs some of it again
				target=$(( actual + floor - avail > ram ? ram : actual + floor - avail ))
			fi
		fi
		[ -n "$target" ] || continue
		qmp_ask "{\"execute\":\"balloon\",\"arguments\":{\"value\":$target}}" >/dev/null
		from="$actual"
		if [ "$target" -ge "$ram" ]; then
			own=""
			echo "memory:   all of RenkuOS's memory is its own again"
		else
			own="$target"
			echo "memory:   $([ "$level" = 1 ] && echo "the Mac has memory again" || echo "the Mac is short of memory") -- RenkuOS has $((target / mb)) MB of its $((ram / mb)) now"
		fi
	done
}

# One clean shutdown per run, however many ways it was asked for (QEMU
# reports a POWERDOWN for each window close; Ctrl-C asks directly).
# $1 says who asked. If the guest cannot take the request -- an image from
# before it, or one not up yet -- a signal quits QEMU at once, which is
# what Ctrl-C always did; a window close leaves QEMU running instead, and
# closing it again is QEMU's own quit, confirmation dialog and all, as it
# was before the dylib took over the first close.
guest_shutdown() {
	local origin="$1" pid="$2" i
	# Saving the session instead, unless the power button is already
	# pressed (a window close with a dylib from before it). A save that
	# fails falls through to the shutdown, the guest running again.
	if [ "$origin" != window ] && [ "$RESUME" = "1" ]; then
		[ -d "$RUN_DIR/suspending" ] && return 0
		suspend_guest && return 0
		[ "$origin" = window-suspend ] && origin=signal
	fi
	mkdir "$RUN_DIR/shutdown-asked" 2>/dev/null || return 0
	echo "shutdown: asking RenkuOS to shut down cleanly (ask again to quit QEMU at once)" 2>/dev/null || true
	# The power button, which a guest with arm64-patch 0049 acts on (the
	# dylib has already pressed it for a window close).
	[ "$origin" = window ] || qmp system_powerdown
	if request_guest_shutdown; then
		echo "shutdown: RenkuOS is shutting down; QEMU quits when it is done" 2>/dev/null || true
	elif [ "$origin" = window ]; then
		echo "shutdown: renku_webdavd did not take the request (an image from before it, or one that is not up) -- if RenkuOS does not power off by itself, quit QEMU's window again to quit it without a clean shutdown" 2>/dev/null || true
		rmdir "$RUN_DIR/shutdown-asked" 2>/dev/null || true
	else
		echo "shutdown: renku_webdavd did not take the request (an image from before it, or one that is not up) -- giving the power button 20 s" 2>/dev/null || true
		for i in $(seq 1 20); do
			[ -n "$pid" ] && alive "$pid" || return 0
			sleep 1
		done
		echo "shutdown: RenkuOS did not power off -- quitting QEMU without a clean shutdown" 2>/dev/null || true
		qmp quit
	fi
}

# Listens to QMP's events on a socket of its own (the main one stays free
# for the dylib and the watchdogs): a POWERDOWN -- what the dylib turns a
# window close into -- asks the guest to shut down, and the SHUTDOWN at the
# end says whether the guest powered off itself ("guest": true) or QEMU
# was quit under it.
qmp_events_loop() {
	local pid="$1" line
	trap '' HUP INT
	for _ in $(seq 1 50); do [ -S "$EVENTS" ] && break; sleep 0.1; done
	{ printf '{"execute":"qmp_capabilities"}\n'; while alive "$pid"; do sleep 2; done; } \
		| nc -U "$EVENTS" 2>/dev/null | while IFS= read -r line; do
			case "$line" in
				*'"event"'*'"POWERDOWN"'*) mkdir -p "$RUN_DIR/powerdown-pressed" 2>/dev/null; guest_shutdown window "$pid" & ;;
				*'"event"'*'"SHUTDOWN"'*) printf '%s\n' "$line" > "$RUN_DIR/shutdown-event" ;;
				# after a QMP stop/cont: the guest's clock missed the pause
				*'"event"'*'"RESUME"'*) [ -f "$RUN_DIR/was-stopped" ] && { rm -f "$RUN_DIR/was-stopped"; send_guest_time "QEMU resumed" & } ;;
				*'"event"'*'"STOP"'*)
					: > "$RUN_DIR/was-stopped"
					# the dylib stopped it for a quit: save the session
					if [ -f "$RUN_DIR/suspend-asked" ]; then
						rm -f "$RUN_DIR/suspend-asked"
						guest_shutdown window-suspend "$pid" &
					fi ;;
			esac
		done
}

# Ctrl-C, SIGTERM, a closed Terminal: the first asks the guest to shut
# down, the next quits QEMU at once.
SIGNALLED=0
on_signal() {
	if [ "$1" = HUP ]; then
		exec >/dev/null 2>&1   # the terminal is gone; echo would fail
	fi
	SIGNALLED=$((SIGNALLED + 1))
	# a session being saved is let finish: a closed Terminal sends HUP and
	# TERM both, and quitting would lose it (a third signal still quits)
	if [ -d "$RUN_DIR/suspending" ] && [ "$SIGNALLED" -lt 3 ]; then
		echo "suspend:  still saving the session (ask twice more to quit QEMU at once)" 2>/dev/null || true
		return 0
	fi
	if [ "$SIGNALLED" -ge 2 ] || [ -d "$RUN_DIR/shutdown-asked" ]; then
		echo "shutdown: quitting QEMU without a clean shutdown" 2>/dev/null || true
		qmp quit
	else
		guest_shutdown signal "${QEMU_PID:-${TRY_PID:-}}" &
	fi
}

SHARE_LOOP_PID=""
EVENTS_LOOP_PID=""
WAKE_LOOP_PID=""
DESKTOP_WATCH_PID=""
cleanup() {
	# (all of it || true: under set -e, one failing command here -- a loop
	# that already ended -- would turn the exit status into 1)
	# (a download under way ends with it; the next run goes on with it)
	[ -n "${UPDATE_LOOP_PID:-}" ] && pkill -P "$UPDATE_LOOP_PID" 2>/dev/null || true
	for p in "$SHARE_LOOP_PID" "$EVENTS_LOOP_PID" "$WAKE_LOOP_PID" "$DESKTOP_WATCH_PID" "${PRESSURE_LOOP_PID:-}" "${BRIDGE_PID:-}" "${UPDATE_LOOP_PID:-}" "${LINUX_CLIP_PID:-}"; do
		if [ -n "$p" ]; then kill "$p" 2>/dev/null || true; fi
	done
	# Also on Ctrl-C or a closed Terminal: a mount left pointing at a
	# server that is gone makes Finder hang on it.
	if [ "$SHARE" = "1" ]; then share_unmount; fi
	rm -rf "$RUN_DIR"
	return 0
}
# Set before QEMU starts: from then on, Ctrl-C must not just end this
# script and leave QEMU (in a group of its own) running unwatched.
trap cleanup EXIT
trap 'on_signal INT' INT
trap 'on_signal TERM' TERM
trap 'on_signal HUP' HUP

# Emulation (TCG) boots several times slower, with longer quiet stretches
# on the serial console that are not the hang the watchdog looks for.
WATCHDOG_SCALE=1
[ "$ACCEL" = "tcg" ] && WATCHDOG_SCALE="${RENKU_TCG_WATCHDOG_SCALE:-4}"

# "To Mac" and notifications (arm64-patch 0058): what is put in the "To Mac"
# folder on RenkuOS's Desktop is moved to the Mac's Downloads
# (RENKU_TO_MAC_DIR), and RenkuOS's notifications are shown on the Mac
# (osascript's "display notification": macOS may ask once whether Script
# Editor may show them; RENKU_NOTIFY_CMD instead, given title, text and
# application). Both through renku_webdavd, so with an image from before
# it nothing happens. RENKU_TO_MAC=0 / RENKU_NOTIFY=0 turn either off.
# Started before QEMU, not after the boot watchdog's budget (40 s, 160 s
# under TCG), and kept for as long as this script runs.
BRIDGE_PID=""
# The Mac's languages, formats and time zone (see "Languages and time
# zone" above), as lines renku_mac (0074) reads; RENKU_MAC_LOCALE gives
# them instead ("languages=ko,en;conventions=ko_KR;timezone=Asia/Seoul"),
# or 0 to leave them out.
mac_locale_text() {
	local tags="" conventions="" zone="" t lang sub languages=""
	case "${RENKU_MAC_LOCALE:-}" in
		0) return 0 ;;
		?*) printf '%s\nend\n' "$RENKU_MAC_LOCALE" | tr ';' '\n'; return 0 ;;
	esac
	if [ "$OS" = "Darwin" ]; then
		tags="$(defaults read -g AppleLanguages 2>/dev/null | tr -d ' "(),' | grep -v '^$' || true)"
		conventions="$(defaults read -g AppleLocale 2>/dev/null | sed 's/@.*//' || true)"
		zone="$(readlink /etc/localtime 2>/dev/null | sed 's#.*/zoneinfo/##' || true)"
	else
		tags="$(printf '%s' "${LANGUAGE:-${LANG:-}}" | tr ':' '\n' | sed 's/[.@].*//; s/_/-/')"
		conventions="$(printf '%s' "${LC_ALL:-${LC_TIME:-${LANG:-}}}" | sed 's/[.@].*//')"
		zone="$(cat /etc/timezone 2>/dev/null || readlink /etc/localtime 2>/dev/null | sed 's#.*/zoneinfo/##' || true)"
	fi
	# ko-KR -> ko_KR,ko; zh-Hans-CN -> zh_Hans,zh
	for t in $tags; do
		lang="${t%%-*}"
		sub=""; [ "$t" != "$lang" ] && sub="$(printf '%s' "${t#*-}" | cut -d- -f1)"
		for t in ${sub:+${lang}_$sub} "$lang"; do
			case ",$languages," in *",$t,"*) ;; *) languages="${languages:+$languages,}$t" ;; esac
		done
	done
	case "$conventions" in C|POSIX) conventions="" ;; esac
	printf 'languages=%s\nconventions=%s\ntimezone=%s\nend\n' "$languages" "$conventions" "$zone"
}
if [ "${RENKU_TO_MAC:-1}" != "0" ] || [ "${RENKU_NOTIFY:-1}" != "0" ] || [ "${RENKU_MAC_BRIDGE:-1}" != "0" ]; then
	cat > "$RUN_DIR/mac-bridge.pl" <<'BRIDGE'
# mac-bridge.pl <share URL ending in /> <launcher pid>
#
# Run by run-qemu-renku-arm64.sh for as long as it runs; talks to the
# guest only through its renku_webdavd share (the home folder):
#
#   - "To Mac" on the RenkuOS Desktop: what is put there (a file, or a
#     folder with all it holds) is moved to the Mac, into RENKU_TO_MAC_DIR
#     (~/Downloads), once it has stopped growing;
#   - RenkuOS's notifications: notification_server (0058) writes each one it
#     shows into ~/config/cache/renku-mac-notifications when that folder
#     exists (this makes it); each is shown on the Mac with RENKU_NOTIFY_CMD
#     (title, text, application as its arguments) or, by default, macOS's own
#     notifications through osascript, then removed.
#
#   - the Mac's languages, formats and time zone, for RenkuOS to take where
#     nobody chose yet (renku_mac, 0074): RENKU_MAC_LOCALE_TEXT, written once
#     to ~/config/cache/renku-mac/locale;
#   - applications to open (--open): each file in RENKU_OPEN_SPOOL goes to
#     ~/config/cache/renku-mac/open/, which renku_mac takes;
#   - RenkuOS's applications and their icons, renku_mac's list, kept in
#     RENKU_APPS_MIRROR; the Mac's shortcuts to them (RENKU_MAC_APPS_DIR)
#     follow it once made (tools/mac-apps.pl, --mac-apps);
#   - crashes (0075): a report debug_server writes into
#     ~/config/cache/renku-mac-crashes is kept in RENKU_CRASH_DIR, and the
#     Mac told which application quit;
#   - what kind of computer RenkuOS runs on (RENKU_HOST_KIND, mac or
#     linux), written once to ~/config/cache/renku-mac/host: the Welcome
#     window (0118) says only what works there;
#   - the desktop: a token of this run's goes to
#     ~/config/cache/renku-mac/launcher, and once renku_mac (a job of the
#     desktop's, 0118) has written it back to .../desktop, a "desktop:"
#     line, and with RENKU_FIRST_RUN=1 (the home disk made for this run) a
#     notification that RenkuOS is ready.
#
# RENKU_TO_MAC=0 / RENKU_NOTIFY=0 / RENKU_MAC_BRIDGE=0 (the last four) leave
# them out.
use strict;
use warnings;
use HTTP::Tiny;

my ($base, $owner_pid) = @ARGV;
my ($base_path) = $base =~ m{^https?://[^/]+(/.*)$};
my $http = HTTP::Tiny->new(timeout => 10);
my $to_mac = ($ENV{RENKU_TO_MAC} // '1') ne '0';
my $notify = ($ENV{RENKU_NOTIFY} // '1') ne '0';
my $mac = ($ENV{RENKU_MAC_BRIDGE} // '1') ne '0';
my $locale = $ENV{RENKU_MAC_LOCALE_TEXT} // '';
my $spool = $ENV{RENKU_OPEN_SPOOL} // '';
my $mirror = $ENV{RENKU_APPS_MIRROR} // '';
my $mac_apps = $ENV{RENKU_MAC_APPS_DIR} // '';
my $mac_apps_tool = $ENV{RENKU_MAC_APPS_TOOL} // '';
my @shortcut = split /\n/, ($ENV{RENKU_SHORTCUT_COMMAND} // '');
my $crash_dir = $ENV{RENKU_CRASH_DIR} // '';
my $host_kind = $ENV{RENKU_HOST_KIND} // '';
my $first_run = ($ENV{RENKU_FIRST_RUN} // '0') eq '1';
my $started = time;
my $macdir = 'config/cache/renku-mac/';
my $crashes = 'config/cache/renku-mac-crashes/';
my $mac_dir = $ENV{RENKU_TO_MAC_DIR} || "$ENV{HOME}/Downloads";
my $drop = 'Desktop/To%20Mac/';
my $notes = 'config/cache/renku-mac-notifications/';
my @notes_parents = ('config/', 'config/cache/');
$| = 1;
binmode STDOUT, ':encoding(UTF-8)';

sub unescape { my $s = shift; $s =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge; utf8::decode($s); $s }
sub escape {
	my $s = shift; utf8::encode($s) if utf8::is_utf8($s);
	$s =~ s{([^A-Za-z0-9._~\-/])}{sprintf('%%%02X', ord($1))}ge; $s
}

# PROPFIND depth 1 on a collection: [name, is folder, size, modified] of
# each entry below it, or undef when it is not there.
sub list {
	my ($path) = @_;
	my $r = $http->request('PROPFIND', "$base$path", { headers => { Depth => '1' } });
	return undef unless $r->{status} == 207;
	my @entries;
	for my $resp ($r->{content} =~ m{<D:response>(.*?)</D:response>}gs) {
		my ($href) = $resp =~ m{<D:href>([^<]*)</D:href>} or next;
		my $dir = $resp =~ m{<D:collection\s*/>} ? 1 : 0;
		$href =~ s{^https?://[^/]+}{};
		$href =~ s{/$}{};
		my $self = "$base_path$path";
		$self =~ s{/$}{};
		next if unescape($href) eq unescape($self);   # the collection itself
		my ($name) = $href =~ m{([^/]+)$} or next;
		$name = unescape($name);
		my ($size) = $resp =~ m{<D:getcontentlength>(\d+)<} ;
		my ($mod) = $resp =~ m{<D:getlastmodified>([^<]*)<};
		push @entries, [$name, $dir, $size // 0, $mod // ''];
	}
	return \@entries;
}

# Everything below a path, as "relative name size modified" lines: what
# has to stay the same from one look to the next before it is taken.
sub tree {
	my ($path, $prefix) = @_;
	my $entries = list($path) or return undef;
	my @lines;
	for my $e (sort { $a->[0] cmp $b->[0] } @$entries) {
		my ($name, $dir, $size, $mod) = @$e;
		next if $name =~ /^\./;
		if ($dir) {
			push @lines, "$prefix$name/";
			my $sub = tree($path . escape($name) . '/', "$prefix$name/");
			return undef unless defined $sub;
			push @lines, @$sub;
		} else {
			push @lines, "$prefix$name $size $mod";
		}
	}
	return \@lines;
}

# A name in a Mac folder nothing has yet: "a.txt", "a 2.txt", "a 3.txt"
sub free_name {
	my ($dir, $name) = @_;
	return $name unless -e "$dir/$name";
	my ($stem, $ext) = $name =~ /^(.+?)(\.[^.]*)?$/;
	$ext //= '';
	for (my $n = 2; ; $n++) {
		my $try = "$stem $n$ext";
		return $try unless -e "$dir/$try";
	}
}

sub fetch {
	my ($path, $dest, $dir) = @_;   # a guest file or folder into a Mac path
	if ($dir) {
		my $entries = list("$path/") or return 0;
		mkdir $dest or return 0;
		for my $e (@$entries) {
			next if $e->[0] =~ /^\./;
			fetch($path . '/' . escape($e->[0]), "$dest/$e->[0]", $e->[1]) or return 0;
		}
		return 1;
	}
	unlink "$dest.renku-part";
	my $r = $http->mirror("$base$path", "$dest.renku-part");
	return 0 unless $r->{success} && rename("$dest.renku-part", $dest);
	return 1;
}

sub show_notification {
	my ($title, $text, $app) = @_;
	my @cmd;
	if ($ENV{RENKU_NOTIFY_CMD}) {
		@cmd = ($ENV{RENKU_NOTIFY_CMD}, $title, $text, $app);
	} elsif ($^O eq 'darwin') {
		# the strings as arguments, never as AppleScript source
		@cmd = ('osascript', '-e', 'on run argv',
			'-e', 'display notification (item 2 of argv) with title (item 1 of argv) subtitle (item 3 of argv)',
			'-e', 'end run', $title, $text, $app);
	} elsif (grep { -x "$_/notify-send" } split /:/, $ENV{PATH} // '') {
		@cmd = ('notify-send', $title, $text);
	} else {
		return 0;
	}
	system(@cmd) == 0;
}

sub made {	# MKCOL, true when the collection is there
	my ($path) = @_;
	my $r = $http->request('MKCOL', "$base$path");
	return $r->{status} == 201 || $r->{status} == 405;
}

my %seen;      # top-level "To Mac" entry -> its tree when last looked at
my $made_drop = 0;
my $made_notes = 0;
my ($made_mac, $locale_sent, $made_crashes, $apps_seen, $tick) = (0, 0, 0, '', 0);
my ($host_sent, $token_sent, $desktop_seen) = (0, 0, 0);
my $token = sprintf('%d-%d-%d', $$, time, int(rand(1e9)));
while (kill 0, $owner_pid) {
	$tick++;
	if ($mac) {
		if (!$made_mac) {
			made($_) for @notes_parents;
			$made_mac = made($macdir) && made("${macdir}open/");
		}
		if ($made_mac && !$locale_sent && $locale ne '') {
			my $text = $locale;
			utf8::encode($text) if utf8::is_utf8($text);
			my $r = $http->request('PUT', "$base${macdir}locale", { content => $text });
			$locale_sent = 1 if $r->{success};
		}
		if ($made_mac && !$host_sent && $host_kind ne '') {
			my $r = $http->request('PUT', "$base${macdir}host", { content => "$host_kind\n" });
			$host_sent = 1 if $r->{success};
		}
		# the desktop is up once renku_mac, one of its jobs, has written
		# this run's token back (it looks every 2 s)
		if ($made_mac && !$token_sent) {
			my $r = $http->request('PUT', "$base${macdir}launcher", { content => "$token\n" });
			$token_sent = 1 if $r->{success};
		}
		if ($token_sent && !$desktop_seen) {
			my $r = $http->get("$base${macdir}desktop");
			if ($r->{success} && $r->{content} =~ /^\Q$token\E$/m) {
				$desktop_seen = 1;
				# boot_watchdog's sign that the guest booted
				if ($ENV{RENKU_RUN_DIR} && open(my $up, '>', "$ENV{RENKU_RUN_DIR}/desktop-up")) { close $up }
				print "desktop:  RenkuOS's desktop is up (", time - $started, " s after the launcher started it)\n";
				if ($first_run && $notify) {
					my $where = $host_kind eq 'linux' ? 'this computer' : 'this Mac';
					show_notification('RenkuOS is ready',
						"Its desktop is up. The Welcome window shows what RenkuOS and $where share.",
						'RenkuOS');
				}
			}
		}
		# applications to open, from --open
		if ($made_mac && $spool ne '' && opendir(my $dh, $spool)) {
			for my $f (sort grep { !/^\./ && -f "$spool/$_" } readdir $dh) {
				open(my $in, '<', "$spool/$f") or next;
				local $/;
				my $body = <$in> // '';
				close $in;
				(my $name = "$$-$f") =~ s/[^\w.-]/-/g;
				my $r = $http->request('PUT', "$base${macdir}open/.$name", { content => $body });
				$r = $http->request('MOVE', "$base${macdir}open/.$name",
					{ headers => { Destination => "$base${macdir}open/$name" } }) if $r->{success};
				next unless $r->{success};
				unlink "$spool/$f";
				my ($what) = split /\n/, $body;
				print "open:     $what\n";
			}
			closedir $dh;
		}
		# RenkuOS's applications, every 30 s
		if ($made_mac && $mirror ne '' && $tick % 30 == 3) {
			my $r = $http->get("$base${macdir}apps/list");
			if ($r->{success} && $r->{content} ne $apps_seen) {
				my $list = $r->{content};
				mkdir $mirror;
				my $ok = 1;
				for my $line (split /\n/, $list) {
					my ($n) = $line =~ /^(\d+)\t/ or next;
					my $i = $http->mirror("$base${macdir}apps/$n.rgba", "$mirror/$n.rgba");
					$ok = 0 unless $i->{success} || $i->{status} == 304 || $i->{status} == 404;
				}
				if ($ok && open(my $out, '>', "$mirror/list.part")) {
					print $out $list;
					close $out;
					rename "$mirror/list.part", "$mirror/list";
					$apps_seen = $list;
					# the Mac's shortcuts follow, once made
					if ($mac_apps ne '' && -d $mac_apps && -f $mac_apps_tool && @shortcut) {
						# (the tool prints how many it made: the line says it instead)
						my $made = `perl \Q$mac_apps_tool\E \Q$mirror\E \Q$mac_apps\E @{[map { quotemeta } @shortcut]}`;
						chomp $made;
						$? == 0 and print "apps:     the Mac's shortcuts to RenkuOS's applications are up to date ($made)\n";
					}
				}
			}
		}
		# crashes
		if ($crash_dir ne '') {
			$made_crashes ||= made($crashes);
			for my $e (@{ ($made_crashes ? list($crashes) : undef) // [] }) {
				my ($name, $dir) = @$e;
				next if $dir || $name =~ /^\./;
				my $url = $base . $crashes . escape($name);
				system('mkdir', '-p', $crash_dir);
				my $r = $http->mirror($url, "$crash_dir/$name");
				next unless $r->{success};
				$http->request('DELETE', $url);
				my $app = $name;
				$app =~ s/-\d+-debug-[\d-]+\.report$//;
				print "crash:    $app quit unexpectedly in RenkuOS -- its report: $crash_dir/$name\n";
				show_notification("$app quit unexpectedly",
					"Its report is kept for a bug report (renkuos --report).", 'RenkuOS')
					if $notify;
			}
		}
	}
	if ($to_mac) {
		if (!$made_drop) {
			my $r = $http->request('MKCOL', "$base$drop");
			$made_drop = 1 if $r->{status} == 201 || $r->{status} == 405;
		}
		my $entries = $made_drop ? list($drop) : undef;
		my %now;
		for my $e (@{ $entries // [] }) {
			my ($name, $dir, $size, $mod) = @$e;
			next if $name =~ /^\./;
			my $path = $drop . escape($name);
			my $state = $dir ? tree("$path/", '') : ["$size $mod"];
			next unless defined $state;
			my $key = join("\n", @$state);
			$now{$name} = $key;
			# taken once it looked the same twice running (a copy into
			# the folder has finished) -- an empty folder too
			next unless defined $seen{$name} && $seen{$name} eq $key;
			my $dest_name = free_name($mac_dir, $name);
			if (fetch($path, "$mac_dir/$dest_name", $dir)) {
				$http->request('DELETE', "$base$path" . ($dir ? '/' : ''));
				print "to mac:   $name -> $mac_dir/$dest_name\n";
			} else {
				system('rm', '-rf', "$mac_dir/$dest_name", "$mac_dir/$dest_name.renku-part");
				print "to mac:   could not copy $name to $mac_dir (left in To Mac)\n";
			}
			delete $now{$name};
		}
		%seen = %now;
	}
	if ($notify) {
		if (!$made_notes) {
			$http->request('MKCOL', "$base$_") for @notes_parents;
			my $r = $http->request('MKCOL', "$base$notes");
			$made_notes = 1 if $r->{status} == 201 || $r->{status} == 405;
		}
		for my $e (@{ ($made_notes ? list($notes) : undef) // [] }) {
			my ($name, $dir) = @$e;
			next if $dir || $name =~ /^\./;
			my $url = $base . $notes . escape($name);
			my $r = $http->get($url);
			$http->request('DELETE', $url);
			next unless $r->{success};
			my $body = $r->{content};
			utf8::decode($body);
			my ($app, $title, $text) = split /\n/, $body, 3;
			show_notification($title // '', $text // '', $app // 'RenkuOS');
		}
	}
	sleep 1;
}
BRIDGE
	RENKU_MAC_LOCALE_TEXT="$(mac_locale_text)" RENKU_OPEN_SPOOL="$OPEN_SPOOL" \
	RENKU_APPS_MIRROR="$APPS_MIRROR" RENKU_MAC_APPS_DIR="$MAC_APPS_DIR" \
	RENKU_MAC_APPS_TOOL="$DIR/tools/mac-apps.pl" RENKU_SHORTCUT_COMMAND="$(shortcut_command)" \
	RENKU_CRASH_DIR="${RENKU_REPORT_DIR:-$DIR/reports}/crashes" \
	RENKU_HOST_KIND="$([ "$OS" = Darwin ] && echo mac || echo linux)" RENKU_FIRST_RUN="$FIRST_RUN" \
	RENKU_RUN_DIR="$RUN_DIR" \
		perl "$RUN_DIR/mac-bridge.pl" "$SHARE_BASE/$SHARE_KEY/RenkuOS/" "$$" &
	BRIDGE_PID=$!
fi

# Updates (see "Updates" above): a live session started by qemu-renkuos.sh
# or MacRenkuOS -- a renku-arm64-live.tag next to the ISO says which release
# it is -- looks for a newer release a minute after it starts and every six
# hours, downloads it next to the ISO as renku-arm64-live.iso.next, checked
# against the SHA-256 GitHub gives for it, and tells the Mac. RenkuOS shut
# down from inside puts it in place (install_update); a session saved for
# resuming keeps the old image until then. RENKU_UPDATE=0 turns it off.
TAG_FILE="$(dirname "$ISO")/renku-arm64-live.tag"
NEXT_ISO="$ISO.next"
update_channel() {
	local c="${RENKU_CHANNEL:-$(cat "$(dirname "$ISO")/renku-arm64-live.channel" 2>/dev/null || true)}"
	[ "$c" = beta ] && echo beta || echo stable
}
notify_mac() {	# $1 = title, $2 = text
	[ "${RENKU_NOTIFY:-1}" != "0" ] || return 0
	if [ -n "${RENKU_NOTIFY_CMD:-}" ]; then
		"$RENKU_NOTIFY_CMD" "$1" "$2" "RenkuOS" >/dev/null 2>&1 || true
	elif [ "$OS" = "Darwin" ]; then
		osascript -e 'on run argv' \
			-e 'display notification (item 2 of argv) with title (item 1 of argv)' \
			-e 'end run' "$1" "$2" >/dev/null 2>&1 || true
	elif command -v notify-send >/dev/null 2>&1; then
		notify-send "$1" "$2" >/dev/null 2>&1 || true
	fi
}
check_update() {
	local release latest url digest blocks current
	local api="https://api.github.com/repos/$REPO/releases/latest"
	[ "$(update_channel)" = beta ] && api="https://api.github.com/repos/$REPO/releases?per_page=10"
	release="$(curl -fsSL --max-time 20 "${RENKU_UPDATE_API:-$api}" 2>/dev/null)" || return 0
	# tag, then the .iso.gz's URL, then the .iso's SHA-256 (empty: none
	# given), then the URL of its block list (empty: none)
	{ read -r latest; read -r url; read -r digest; read -r blocks; } < <(printf '%s' "$release" | perl -MJSON::PP -e '
		my $r = eval { JSON::PP->new->decode(join "", <STDIN>) } or exit;
		# of a list, the newest release by its tag (not build-deps)
		($r) = sort { my @a = split /\./, $a->{tag_name}; my @b = split /\./, $b->{tag_name};
		              $b[0] <=> $a[0] || $b[1] <=> $a[1] || $b[2] <=> $a[2] || ($b[3] // 0) <=> ($a[3] // 0) }
		       grep { !$_->{draft} && $_->{tag_name} =~ /^\d{4}\.\d\d\.\d\d(\.\d+)?$/ } @$r
			if ref $r eq "ARRAY";
		exit unless $r;
		my %a = map { $_->{name} => $_ } @{ $r->{assets} || [] };
		my $gz = $a{"renku-arm64-live-current.iso.gz"} or exit;
		my $iso = $a{"renku-arm64-live-current.iso"} || {};
		my ($sha) = ($iso->{digest} // "") =~ /^sha256:([0-9a-f]{64})$/;
		my $blocks = $a{"renku-arm64-live-current.iso.blocks"} || {};
		print "$r->{tag_name}\n$gz->{browser_download_url}\n", $sha // "", "\n",
			$blocks->{browser_download_url} // "", "\n";') || return 0
	current="$(cat "$TAG_FILE" 2>/dev/null || true)"
	[ -n "$latest" ] && [ -n "$url" ] && [ "$latest" != "$current" ] || return 0
	# only a newer one (a beta Mac back on stable waits for stable to catch
	# up), and not the one rolled back from
	[ "$(printf '%s\n%s\n' "$latest" "${current:-0}" | sort -V | tail -1)" = "$latest" ] || return 0
	local skip
	skip="$(cat "$(dirname "$ISO")/renku-arm64-live.skip" 2>/dev/null || true)"
	[ -z "$skip" ] || [ "$(printf '%s\n%s\n' "$latest" "$skip" | sort -V | tail -1)" = "$latest" ] \
		&& [ "$latest" != "$skip" ] || return 0
	[ -f "$NEXT_ISO" ] && [ "$(cat "$NEXT_ISO.tag" 2>/dev/null)" = "$latest" ] && return 0
	# the SHA-256 from the release's signed list (tools/release-sums.sh);
	# GitHub's own only for a release from before they were signed
	local signed rc=0
	if [ -f "$DIR/tools/release-sums.sh" ]; then
		signed="$(bash "$DIR/tools/release-sums.sh" "$latest" renku-arm64-live-current.iso)" || rc=$?
		case "$rc" in
			0) digest="$signed" ;;
			2) ;;
			*) echo "update:   RenkuOS $latest is not signed by this project -- not taking it" >&2
			   return 0 ;;
		esac
	fi
	echo "update:   RenkuOS $latest is out (this is ${current:-unknown}) -- downloading it"
	[ "$(cat "$NEXT_ISO.part.tag" 2>/dev/null)" = "$latest" ] || rm -f "$NEXT_ISO.gz.part"
	echo "$latest" > "$NEXT_ISO.part.tag"
	# only the blocks that changed, where the release lists them
	if [ -n "$blocks" ] && [ -s "$ISO" ] && [ -f "$DIR/tools/iso-delta.pl" ] \
		&& curl -fsSL --max-time 60 -o "$NEXT_ISO.blocks" "$blocks" 2>/dev/null \
		&& RENKU_PROGRESS=none nice -n 10 perl "$DIR/tools/iso-delta.pl" update "$ISO" "$NEXT_ISO.blocks" \
			"${blocks%.blocks}" "$NEXT_ISO.part" \
		&& { [ -z "$digest" ] || [ "$(shasum -a 256 "$NEXT_ISO.part" | cut -d' ' -f1)" = "$digest" ]; }; then
		rm -f "$NEXT_ISO.blocks" "$NEXT_ISO.gz.part" "$NEXT_ISO.part.tag"
		mv -f "$NEXT_ISO.part" "$NEXT_ISO"
		echo "$latest" > "$NEXT_ISO.tag"
		tm_exclude "$NEXT_ISO"
		echo "update:   RenkuOS $latest is ready (only what changed was downloaded); it is put in place when RenkuOS shuts down"
		notify_mac "RenkuOS $latest is ready" "Shut RenkuOS down (Deskbar > Shut Down) and start it again to update. Your home folder and apps stay."
		return 0
	fi
	rm -f "$NEXT_ISO.blocks"
	touch "$NEXT_ISO.gz.part"
	tm_exclude "$NEXT_ISO.gz.part"
	# at low priority, and resumed where it stopped
	nice -n 10 curl -fsL --retry 3 -C - -o "$NEXT_ISO.gz.part" "$url" 2>/dev/null || {
		echo "update:   the download stopped; it goes on at the next look" >&2
		return 0
	}
	if ! gzip -dc "$NEXT_ISO.gz.part" > "$NEXT_ISO.part" 2>/dev/null \
		|| { [ -n "$digest" ] && [ "$(shasum -a 256 "$NEXT_ISO.part" | cut -d' ' -f1)" != "$digest" ]; }; then
		echo "update:   the download of $latest is not the image released -- trying again at the next look" >&2
		rm -f "$NEXT_ISO.part" "$NEXT_ISO.gz.part" "$NEXT_ISO.part.tag"
		return 0
	fi
	rm -f "$NEXT_ISO.gz.part" "$NEXT_ISO.part.tag"
	mv -f "$NEXT_ISO.part" "$NEXT_ISO"
	echo "$latest" > "$NEXT_ISO.tag"
	tm_exclude "$NEXT_ISO"
	echo "update:   RenkuOS $latest is ready; it is put in place when RenkuOS shuts down"
	notify_mac "RenkuOS $latest is ready" "Shut RenkuOS down (Deskbar > Shut Down) and start it again to update. Your home folder and apps stay."
}
update_loop() {
	local pid="$1" i
	trap '' HUP INT
	sleep "${RENKU_UPDATE_DELAY:-60}"
	while alive "$pid"; do
		check_update
		for ((i = 0; i < 2160; i++)); do
			alive "$pid" || return 0
			sleep 10
		done
	done
}
# The downloaded release in place of the ISO, after a shutdown from inside.
# The overlay belongs to the old image and goes, with its copies; the home
# disk stays (apps installed with pkgman come back at the first login).
install_update() {
	[ "$LIVE" = "1" ] && [ -f "$NEXT_ISO" ] && [ -f "$NEXT_ISO.tag" ] && [ -f "$TAG_FILE" ] || return 0
	[ "$(cat "$NEXT_ISO.tag")" != "$(cat "$TAG_FILE")" ] || { rm -f "$NEXT_ISO" "$NEXT_ISO.tag"; return 0; }
	mv -f "$NEXT_ISO" "$ISO" || return 0
	# for qemu-renkuos.sh --rollback
	cp -f "$TAG_FILE" "$(dirname "$ISO")/renku-arm64-live.prev"
	rm -f "$(dirname "$ISO")/renku-arm64-live.skip"
	mv -f "$NEXT_ISO.tag" "$TAG_FILE"
	rm -f "$BOOT_IMAGE" "$BOOT_IMAGE.clean" "$BOOT_IMAGE.before-restore"
	echo "update:   RenkuOS $(cat "$TAG_FILE") is in place; it starts the next time"
}
UPDATE_LOOP_PID=""

# Linux: the clipboard's host end (see "Linux" above); from before the boot
# (what is copied while RenkuOS boots is not lost), and ends with this script
LINUX_CLIP_PID=""
if [ "$LINUX_CLIP" = "1" ]; then
	python3 -I "$DIR/tools/linux-clipboard.py" "$CLIP_PORT" "$$" </dev/null &
	LINUX_CLIP_PID=$!
	echo "clipboard: shared with this desktop ($([ -n "${WAYLAND_DISPLAY:-}" ] && command -v wl-paste >/dev/null 2>&1 && echo wl-clipboard || echo xclip))"
fi

PANIC_MARKER="/tmp/renku-arm64-panic.$$"
rm -f "$PANIC_MARKER"

# virgl that did not get RenkuOS to its desktop (see "OpenGL in the
# guest" above): QEMU quit before the guest booted (its OpenGL display or
# virglrenderer), the boot hung, or no desktop came (desktop_watchdog).
# This run ends -- what it started, its directory -- and the launcher starts
# again, as it was asked, in 2D, with Homebrew's QEMU instead of a fetched
# one. Once: that run is 2D.
gpu_fallback() {	# $1 = why
	echo "gpu:      $1 -- starting RenkuOS again in 2D (RENKU_GPU=2d, or renkuos --gpu 2d, always starts so)" >&2
	[ -n "${PANIC_WATCHDOG_PID:-}" ] && kill "$PANIC_WATCHDOG_PID" 2>/dev/null || true
	cleanup
	trap - EXIT INT TERM HUP
	if [ -n "${RENKU_QEMU_DIR:-}" ] && [ -f "$RENKU_QEMU_DIR/.release" ]; then
		unset RENKU_QEMU_DIR
	fi
	export RENKU_GPU=2d
	local args=() a
	for a in ${ORIG_ARGS[@]+"${ORIG_ARGS[@]}"}; do
		case "$a" in --gpu=*) ;; *) args+=("$a") ;; esac
	done
	exec "$DIR/$(basename "${BASH_SOURCE[0]}")" ${args[@]+"${args[@]}"}
}

# Whether RenkuOS's desktop is up: renku_windows (0067), which runs once
# someone is logged in, lists a window or more (the Deskbar's at least).
desktop_answers() {
	[ "${RENKU_GPU_TEST_FAIL:-}" = desktop ] && return 1
	perl -MIO::Socket::INET -e '
		$SIG{ALRM} = sub { exit 1 }; alarm 5;
		my $s = IO::Socket::INET->new(PeerAddr => "127.0.0.1", PeerPort => $ARGV[0], Timeout => 3) or exit 1;
		while (my $l = <$s>) { exit($1 > 0 ? 0 : 1) if $l =~ /^windows (\d+)/ }
		exit 1' "$SEAM_PORT" 2>/dev/null
}
# With virgl: no desktop within RENKU_GPU_DESKTOP_WAIT seconds (240; four
# times that under TCG) of QEMU's start, RenkuOS is shut down, and
# gpu_fallback starts it again in 2D. Through seamless's port: without it
# (RENKU_SEAMLESS=0) nothing is watched. Not while a shutdown or a save is
# under way.
desktop_watchdog() {
	local pid="$1" budget start i
	trap '' HUP INT
	budget=$(( ${RENKU_GPU_DESKTOP_WAIT:-240} * WATCHDOG_SCALE ))
	start=$SECONDS
	while [ $((SECONDS - start)) -lt "$budget" ]; do
		alive "$pid" || return 0
		[ -d "$RUN_DIR/shutdown-asked" ] || [ -d "$RUN_DIR/powerdown-pressed" ] \
			|| [ -d "$RUN_DIR/suspending" ] && return 0
		desktop_answers && return 0
		sleep 3
	done
	alive "$pid" || return 0
	[ -d "$RUN_DIR/shutdown-asked" ] || [ -d "$RUN_DIR/powerdown-pressed" ] && return 0
	echo "RenkuOS did not reach its desktop with virgl in ${budget}s" > "$RUN_DIR/gpu-fallback"
	guest_shutdown signal "$pid"
	for i in $(seq 1 90); do alive "$pid" || return 0; sleep 1; done
	qmp quit
	for i in $(seq 1 10); do alive "$pid" || return 0; sleep 1; done
	kill -9 "$pid" 2>/dev/null || true
}

QEMU_PID=""
RESUME_SMP_NOW=4
# A saved session first (see "Suspend and resume" above); a fresh boot when
# it cannot be loaded.
if [ "$RESUMING" = "1" ]; then
	echo "resume:   picking up RenkuOS where it was ($(date -r "$STATE" '+%Y-%m-%d %H:%M'))"
	RESUME_SMP_NOW="$RESUME_SMP"
	launch_qemu "$RESUME_SMP" resume
	TRY_PID="$LAST_LAUNCH_PID"
	qmp_events_loop "$TRY_PID" &
	EVENTS_LOOP_PID=$!
	if resume_guest "$TRY_PID"; then
		QEMU_PID="$TRY_PID"
		rm -f "$STATE" "$STATE.info"
		# its clock stood still while it was saved
		send_guest_time "resumed" >/dev/null 2>&1 &
	else
		echo "resume:   the saved session could not be loaded -- starting afresh, as after a power cut (--restore boots the last clean copy)" >&2
		kill -9 "$TRY_PID" 2>/dev/null || true
		wait "$TRY_PID" 2>/dev/null || true
		kill "$EVENTS_LOOP_PID" 2>/dev/null || true
		rm -f "$STATE" "$STATE.info"
		RESUMING=0
		HOLD_ARGS=()
	fi
fi
# vCPUs: RENKU_SMP, else the Mac's performance cores (the host's processors
# on Linux), at most 8; it used to be 4. A boot that hangs (see
# boot_watchdog) is tried again at 4, 2 and 1, as before. An image with
# arm64-patch 0122 takes its PCI devices' interrupts as MSIs, not on the
# shared PCI interrupt the storm boot_watchdog looks for was seen on.
if [ -n "${RENKU_SMP:-}" ]; then
	SMP_FIRST="$RENKU_SMP"
elif [ "$OS" = "Darwin" ]; then
	SMP_FIRST="$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || sysctl -n hw.physicalcpu 2>/dev/null)"
else
	SMP_FIRST="$(nproc 2>/dev/null)"
fi
case "$SMP_FIRST" in ''|*[!0-9]*|0) SMP_FIRST=4 ;; esac
[ -n "${RENKU_SMP:-}" ] || [ "$SMP_FIRST" -le 8 ] || SMP_FIRST=8
SMP_LIST="$SMP_FIRST"
for n in 4 2 1; do [ "$n" -lt "$SMP_FIRST" ] && SMP_LIST="$SMP_LIST $n"; done
for SMP_TRY in $SMP_LIST; do
	[ -n "$QEMU_PID" ] && break
	RESUME_SMP_NOW="$SMP_TRY"
	[ "$SMP_TRY" = "$SMP_FIRST" ] || echo "boot watchdog: retrying at -smp $SMP_TRY after a hung attempt (see AGENTS.md's QEMU gotchas)" >&2
	launch_qemu "$SMP_TRY"
	TRY_PID="$LAST_LAUNCH_PID"
	# Listening from the start: a window closed while the guest boots must
	# still turn into a shutdown request, not be lost.
	qmp_events_loop "$TRY_PID" &
	EVENTS_LOOP_PID=$!
	BUDGET=$((40 * WATCHDOG_SCALE))
	[ "$SMP_TRY" = "2" ] && BUDGET=$((60 * WATCHDOG_SCALE))
	[ "$SMP_TRY" = "1" ] && BUDGET=$((90 * WATCHDOG_SCALE))
	if boot_watchdog "$BUDGET" "$TRY_PID"; then
		echo "boot watchdog: hung at -smp $SMP_TRY, killing and falling back" >&2
		kill -9 "$TRY_PID" 2>/dev/null || true
		wait "$TRY_PID" 2>/dev/null || true
		kill "$EVENTS_LOOP_PID" 2>/dev/null || true
		[ "$GPU_MODE" = virgl ] && gpu_fallback "RenkuOS hung booting with virgl"
		continue
	fi
	# QEMU quit by itself before the guest booted, nobody asking it to
	if [ "$GPU_MODE" = virgl ] && ! alive "$TRY_PID" && [ ! -d "$RUN_DIR/shutdown-asked" ] \
			&& [ ! -d "$RUN_DIR/powerdown-pressed" ] && [ ! -d "$RUN_DIR/suspending" ] \
			&& ! grep -q '"guest": *true' "$RUN_DIR/shutdown-event" 2>/dev/null; then
		gpu_status=0
		wait "$TRY_PID" 2>/dev/null || gpu_status=$?
		if [ "$gpu_status" != 0 ]; then
			kill "$EVENTS_LOOP_PID" 2>/dev/null || true
			gpu_fallback "QEMU quit (status $gpu_status) before RenkuOS booted with virgl -- its OpenGL display or virglrenderer did not start"
		fi
	fi
	QEMU_PID="$TRY_PID"
	break
done

if [ -z "$QEMU_PID" ]; then
	echo "RenkuOS did not boot cleanly even at -smp 1 -- this is the host-side QEMU/hvf issue documented in AGENTS.md, not something a retry here can work around" >&2
	make_report "boot hung at every vCPU count"
	exit 1
fi

panic_watchdog "$QEMU_PID" &
PANIC_WATCHDOG_PID=$!

if [ "$GPU_MODE" = virgl ] && [ -n "$SEAM_PORT" ]; then
	desktop_watchdog "$QEMU_PID" &
	DESKTOP_WATCH_PID=$!
fi

if [ "$SHARE" = "1" ]; then
	share_mount_loop "$QEMU_PID" &
	SHARE_LOOP_PID=$!
fi

wake_loop "$QEMU_PID" &
WAKE_LOOP_PID=$!

PRESSURE_LOOP_PID=""
if [ "${RENKU_BALLOON:-1}" = "1" ] && [ "${RENKU_MEMORY_RETURN:-1}" = "1" ]; then
	pressure_loop "$QEMU_PID" &
	PRESSURE_LOOP_PID=$!
fi

if [ "$LIVE" = "1" ] && [ -f "$TAG_FILE" ] && [ "${RENKU_UPDATE:-1}" != "0" ]; then
	update_loop "$QEMU_PID" &
	UPDATE_LOOP_PID=$!
	disown "$UPDATE_LOOP_PID" 2>/dev/null || true   # no "Terminated" when it is ended
fi

# A clean copy of the disk after the guest shut down by itself (see "Clean
# copies" above); after anything else, a pointer to the last one.
after_exit() {
	local image
	# A saved session (see "Suspend and resume" above): what it belongs to
	# is written now that QEMU, and its writes to the disks, are done.
	if [ -f "$RUN_DIR/suspended" ] && [ -f "$STATE.part" ]; then
		{
			echo "qemu $(qemu_version)"
			echo "format $(cat "$RUN_DIR/suspended")"
			echo "smp $(cat "$RUN_DIR/suspended-smp" 2>/dev/null || echo 4)"
			echo "boot_bus $RENKU_BOOT_BUS"
			echo "share_key $SHARE_KEY"
			echo "control_key $CONTROL_KEY"
			disk_fingerprint
		} > "$STATE.info.part"
		chmod 600 "$STATE.info.part" "$STATE.part"
		mv -f "$STATE.part" "$STATE"
		mv -f "$STATE.info.part" "$STATE.info"
		echo "suspend:  saved ($(du -h "$STATE" | cut -f1) on disk) -- RenkuOS picks up where it was the next time it starts (RENKU_RESUME=0 starts afresh)"
		return 0
	fi
	rm -f "$STATE.part"
	if grep -q '"guest": *true' "$RUN_DIR/shutdown-event" 2>/dev/null; then
		# shut down from inside: no session to pick up
		rm -f "$STATE" "$STATE.info"
		install_update
	fi
	if [ "$SNAPSHOT" = "1" ] && grep -q '"guest": *true' "$RUN_DIR/shutdown-event" 2>/dev/null; then
		for image in "${SNAPSHOT_IMAGES[@]}"; do
			[ -f "$image" ] || continue
			if clone_file "$image" "$image.clean"; then
				tm_exclude "$image.clean"
				echo "snapshot: clean copy kept as $image.clean (--restore boots it)"
			else
				echo "snapshot: no clean copy -- $(dirname "$image") is not on a filesystem with clones (APFS)" >&2
			fi
		done
	elif [ -f "$BOOT_IMAGE.clean" ]; then
		echo "QEMU ended without a clean shutdown of the guest. If RenkuOS does not boot properly next time, --restore brings back the clean copy of $(date -r "$BOOT_IMAGE.clean" '+%Y-%m-%d %H:%M')." >&2
	fi
}

# Exit 42 means panic_watchdog quit qemu itself after a guest kernel panic
# -- distinct from qemu's own exit status (0 for a clean guest shutdown,
# nonzero for qemu itself failing) so a caller
# can tell a corrupted disk apart from an ordinary exit.
finish() {
	kill "$PANIC_WATCHDOG_PID" 2>/dev/null || true
	wait "$PANIC_WATCHDOG_PID" 2>/dev/null || true
	# the event loop may still be writing what QMP said last
	for _ in 1 2 3 4 5 6 7 8 9 10; do
		[ -f "$RUN_DIR/shutdown-event" ] && break
		sleep 0.2
	done
	after_exit
	if [ -f "$PANIC_MARKER" ]; then
		rm -f "$PANIC_MARKER"
		make_report "guest panic"
		exit 42
	fi
	[ "$1" = "0" ] || make_report "QEMU exited with status $1"
	exit "$1"
}

# Waits for QEMU, through any number of traps: a signal interrupts `wait`
# (status > 128) while QEMU itself carries on shutting the guest down.
wait_qemu() {
	local status
	while true; do
		status=0
		wait "$QEMU_PID" 2>/dev/null || status=$?
		if [ "$status" -le 128 ] || ! alive "$QEMU_PID"; then
			if [ "$status" -gt 128 ]; then
				# interrupted, and QEMU ended meanwhile: its own status
				local again=0
				wait "$QEMU_PID" 2>/dev/null || again=$?
				[ "$again" != 127 ] && status="$again"
			fi
			return "$status"
		fi
	done
}



status=0
wait_qemu || status=$?
if [ -f "$RUN_DIR/gpu-fallback" ]; then
	gpu_fallback "$(cat "$RUN_DIR/gpu-fallback")"
fi
finish "$status"
