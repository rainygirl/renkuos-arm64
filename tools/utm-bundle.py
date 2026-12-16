#!/usr/bin/env python3
"""RenkuOS as a UTM virtual machine: a RenkuOS.utm bundle, zipped.

    tools/utm-bundle.py renku-arm64-live.iso RenkuOS-UTM.zip

For people who run their virtual machines in UTM (https://mac.getutm.app)
rather than through run-qemu-renku-arm64.sh. Unzipped and opened, UTM shows
"RenkuOS"; started, it boots the live medium, as `--live` does.

What the launcher's own command line requires (AGENTS.md), in UTM's terms:

- The live medium on USB, and on an xhci controller of its own. UTM puts
  USB drives on the controller that also has its tablet, mouse and
  keyboard, and four devices on one controller break the guest's keyboard.
  So the drive is UTM's interface "None" (a -drive and nothing else), and
  AdditionalArguments add the controller and the usb-storage device that
  uses it. The image is written to as the live overlay is (the bundle is
  the user's own copy).
- The home disk (arm64-patch 0048): a qcow2 marked RENKUOS-HOME-BLANK, on
  VirtIO (virtio-blk-pci, transitional: fine since 0051).
- virtio-gpu-pci, resized with UTM's window (0040, 0049); -cpu host under
  Apple's hypervisor.
- Clipboard sharing and the shared directory (SPICE WebDAV) on: vm_agent
  (0083-0086) answers both, the shared directory as /Mac.

The keys are the ones UTM's decoders require (utmapp/UTM, Configuration/
UTMQemuConfiguration*.swift, ConfigurationVersion 4); `--check` checks a
config.plist for them.
"""

import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import uuid
import zipfile

NAME = "RenkuOS"
LIVE_IMAGE = "RenkuOS-live.img"
HOME_IMAGE = "RenkuOS-home.qcow2"
HOME_SIZE = "64G"


def config(live_id, home_id):
    mac = "52:54:00:%02x:%02x:%02x" % tuple(os.urandom(3))
    return {
        "Backend": "QEMU",
        "ConfigurationVersion": 4,
        "Information": {
            "Name": NAME,
            "IconCustom": False,
            "Notes": "RenkuOS arm64 (https://github.com/rainygirl/renkuos-arm64), the live "
                     "medium. The clipboard and a shared directory (as /Mac) work through "
                     "vm_agent.",
            "UUID": str(uuid.uuid4()).upper(),
        },
        "System": {
            "Architecture": "aarch64",
            "Target": "virt",
            "CPU": "host",
            "CPUFlagsAdd": [],
            "CPUFlagsRemove": [],
            "CPUCount": 4,
            "ForceMulticore": False,
            "MemorySize": 4096,
            "JITCacheSize": 0,
        },
        "QEMU": {
            "DebugLog": False,
            "UEFIBoot": True,
            "RNGDevice": True,
            "BalloonDevice": False,
            "TPMDevice": False,
            "Hypervisor": True,
            "TSO": False,
            "RTCLocalTime": False,
            "PS2Controller": False,
            "AdditionalArguments": [
                "-device", "qemu-xhci,id=renkumedium",
                "-device", "usb-storage,bus=renkumedium.0,drive=drive%s,bootindex=1" % live_id,
            ],
        },
        "Input": {
            "UsbBusSupport": "3.0",
            "UsbSharing": False,
            "MaximumUsbShare": 3,
        },
        "Sharing": {
            "DirectoryShareMode": "WebDAV",
            "DirectoryShareReadOnly": False,
            "ClipboardSharing": True,
        },
        "Display": [{
            "Hardware": "virtio-gpu-pci",
            "DynamicResolution": True,
            "UpscalingFilter": "Linear",
            "DownscalingFilter": "Linear",
            "NativeResolution": True,
        }],
        "Drive": [
            # (UTM gives boot index 0 to the first drive it makes a device
            # for, the home disk -- blank, so the firmware goes on to the
            # live medium's, 1, above; the same index twice QEMU refuses)
            {"ImageName": LIVE_IMAGE, "ImageType": "Disk", "Interface": "None",
             "Identifier": live_id, "ReadOnly": False},
            {"ImageName": HOME_IMAGE, "ImageType": "Disk", "Interface": "VirtIO",
             "Identifier": home_id, "ReadOnly": False},
        ],
        "Network": [{
            "Mode": "Shared",
            "Hardware": "virtio-net-pci",
            "MacAddress": mac,
            "IsolateFromHost": False,
            "PortForward": [],
        }],
        "Serial": [],
        "Sound": [],
    }


# what UTM's decoders take with decode(), not decodeIfPresent()
REQUIRED = {
    "": ["Information", "System", "QEMU", "Input", "Sharing", "Display", "Drive",
         "Network", "Serial", "Sound"],
    "Information": ["Name", "IconCustom", "UUID"],
    "System": ["Architecture", "Target", "CPU", "CPUFlagsAdd", "CPUFlagsRemove", "CPUCount",
               "ForceMulticore", "MemorySize", "JITCacheSize"],
    "QEMU": ["DebugLog", "UEFIBoot", "RNGDevice", "BalloonDevice", "TPMDevice", "Hypervisor",
             "RTCLocalTime", "PS2Controller", "AdditionalArguments"],
    "Input": ["UsbBusSupport", "UsbSharing", "MaximumUsbShare"],
    "Sharing": ["DirectoryShareMode", "DirectoryShareReadOnly", "ClipboardSharing"],
    "Display[]": ["Hardware", "DynamicResolution", "UpscalingFilter", "DownscalingFilter",
                  "NativeResolution"],
    "Drive[]": ["ImageType", "Interface", "Identifier"],
    "Network[]": ["Mode", "Hardware", "MacAddress", "IsolateFromHost", "PortForward"],
}


def check(plist, data_dir=None):
    problems = []
    for where, keys in REQUIRED.items():
        if where == "":
            parts = [plist]
        elif where.endswith("[]"):
            parts = plist.get(where[:-2], [])
        else:
            parts = [plist.get(where, {})]
        for part in parts:
            for key in keys:
                if key not in part:
                    problems.append("%s: no %s" % (where or "top", key))
    if plist.get("ConfigurationVersion", 0) > 4:
        problems.append("ConfigurationVersion above 4")
    ids = [d["Identifier"] for d in plist.get("Drive", [])]
    for argument in plist.get("QEMU", {}).get("AdditionalArguments", []):
        if "drive=drive" in argument and not any("drive=drive" + i in argument for i in ids):
            problems.append("an additional argument names a drive there is not: " + argument)
    if data_dir is not None:
        for drive in plist.get("Drive", []):
            name = drive.get("ImageName")
            if name and not os.path.exists(os.path.join(data_dir, name)):
                problems.append("no Data/" + name)
    return problems


def home_disk(path):
    """Empty, but for the marker that tells RenkuOS it may make its home
    volume of it (arm64-patch 0048), as run-qemu-renku-arm64.sh makes it."""
    with tempfile.NamedTemporaryFile(delete=False) as marker:
        marker.write(b"RENKUOS-HOME-BLANK" + bytes(494))
    try:
        subprocess.run(["qemu-img", "create", "-q", "-f", "qcow2", path, HOME_SIZE], check=True)
        subprocess.run(["qemu-io", "-f", "qcow2", "-c", "write -q -s %s 0 512" % marker.name, path],
                       check=True, stdout=subprocess.DEVNULL)
    finally:
        os.unlink(marker.name)


def main(argv):
    if len(argv) == 3 and argv[1] == "--check":
        bundle = argv[2]
        with open(os.path.join(bundle, "config.plist"), "rb") as f:
            problems = check(plistlib.load(f), os.path.join(bundle, "Data"))
        for problem in problems:
            print(problem)
        return 1 if problems else 0
    if len(argv) != 3:
        print(__doc__.strip().splitlines()[2].strip(), file=sys.stderr)
        return 2
    iso, out = argv[1], argv[2]
    work = tempfile.mkdtemp(prefix="renku-utm-")
    try:
        bundle = os.path.join(work, NAME + ".utm")
        data = os.path.join(bundle, "Data")
        os.makedirs(data)
        live_id, home_id = str(uuid.uuid4()).upper(), str(uuid.uuid4()).upper()
        plist = config(live_id, home_id)
        shutil.copyfile(iso, os.path.join(data, LIVE_IMAGE))
        home_disk(os.path.join(data, HOME_IMAGE))
        with open(os.path.join(bundle, "config.plist"), "wb") as f:
            plistlib.dump(plist, f)
        problems = check(plist, data)
        if problems:
            print("\n".join(problems), file=sys.stderr)
            return 1
        tmp = out + ".tmp"
        with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
            for folder, _, names in os.walk(bundle):
                for name in sorted(names):
                    path = os.path.join(folder, name)
                    z.write(path, os.path.relpath(path, work))
        os.replace(tmp, out)
        print("%s: %s.utm (%d MB)" % (out, NAME, os.path.getsize(out) >> 20))
        return 0
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
