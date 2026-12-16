#!/usr/bin/env python3
"""End-to-end test of vm_agent's SPICE side, from the host.

    vm_agent_test.py <socket dir> <ssh command...>

The VM runs RenkuOS with com.redhat.spice.0 on <socket dir>/agent.sock and
org.spice-space.webdav.0 on <socket dir>/webdav.sock (run-qemu-renku-arm64.sh
with RENKU_AGENT_SOCKETS), as UTM would give them; this plays the SPICE
client. Started as the VM is, so the client is there when vm_agent comes
up; it waits for the desktop (vm_agent's hello) and for SSH itself.
tests/vm-agent.sh runs it.

From air/OS (https://github.com/airos-works/haiku, tools/vm-agent/,
commit da1078a938), MIT License, Copyright 2026 air/OS. RenkuOS: its
cliptool is /bin/vm_cliptool; the pictures are skipped without Pillow; the
folder the client shares, as /Mac (arm64-patch 0086), is tested last.
"""

import hashlib
import io
import os
import struct
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import spice_host as sh

sockets = sys.argv[1]
ssh = sys.argv[2:]
failures = []


def guest(command, check=True, binary=False):
    result = subprocess.run(ssh + [command], capture_output=True, timeout=120)
    if check and result.returncode != 0:
        raise RuntimeError("%s: %s" % (command, result.stderr.decode()))
    return result.stdout if binary else result.stdout.decode(errors="replace")


def check(name, condition, detail=""):
    print("%s %s %s" % ("PASS" if condition else "FAIL", name, detail))
    if not condition:
        failures.append(name)


def wait_for(predicate, timeout=10):
    deadline = time.time() + timeout
    while time.time() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.3)
    return predicate()


try:
    import PIL  # noqa: F401
    HAVE_PIL = True
except ImportError:
    HAVE_PIL = False
    print("SKIP pictures: no Pillow")


def png_bytes(width, height, color):
    from PIL import Image
    out = io.BytesIO()
    Image.new("RGB", (width, height), color).save(out, "PNG")
    return out.getvalue()


BOOT_WAIT = int(os.environ.get("BOOT_WAIT", "900"))
for _ in range(120):
    if all(os.path.exists(os.path.join(sockets, n)) for n in ("agent.sock", "webdav.sock")):
        break
    time.sleep(0.5)
agent = sh.Agent(os.path.join(sockets, "agent.sock"))
root = tempfile.mkdtemp(prefix="vm_agent_dav_")
dav = sh.WebDAVServer(os.path.join(sockets, "webdav.sock"), root)
with open(os.path.join(root, "shared-at-boot.txt"), "w") as f:
    f.write("there from the start\n")
print("      the SPICE client is connected; waiting for vm_agent", flush=True)

# 1. hello: the guest announces itself (and asks for ours) when the host
# side connects -- here, once its desktop is up
agent.receive(sh.ANNOUNCE_CAPABILITIES, timeout=BOOT_WAIT)
print("      vm_agent said hello; waiting for SSH", flush=True)
deadline = time.time() + BOOT_WAIT
while subprocess.run(ssh + ["true"], capture_output=True, timeout=60).returncode != 0:
    if time.time() > deadline:
        check("ssh", False, "no login")
        sys.exit(1)
    time.sleep(3)
check("capabilities", agent.guest_caps is not None
      and agent.guest_caps & (1 << sh.CAP_CLIPBOARD_BY_DEMAND),
      "caps %#x" % (agent.guest_caps or 0))
agent.announce(True)
time.sleep(1)
agent.drain()

# 2. host -> guest text
text = "Grüße from the host ✓ " + str(time.time())
agent.grab(sh.TYPE_TEXT)
requested = agent.expect_request()
check("host text: requested", requested == sh.TYPE_TEXT, str(requested))
agent.clipboard(sh.TYPE_TEXT, text.encode())
got = wait_for(lambda: guest("vm_cliptool text", check=False) == text and text)
check("host text: on the guest's clipboard", got == text, repr(guest("vm_cliptool text", check=False)))
# no echo: the guest must not grab back what came from the host
try:
    agent.expect_grab(timeout=2)
    check("host text: not sent back", False)
except TimeoutError:
    check("host text: not sent back", True)

# 3. guest -> host text
text = "copied in air/OS " + str(time.time())
guest("vm_cliptool set-text '%s'" % text)
types = agent.expect_grab()
check("guest text: grabbed", types == [sh.TYPE_TEXT], str(types))
ctype, data = agent.request(sh.TYPE_TEXT)
check("guest text: data", ctype == sh.TYPE_TEXT and data.decode() == text, repr(data))

# 4. host -> guest image
if HAVE_PIL:
  png = png_bytes(64, 48, (200, 30, 90))
  agent.grab(sh.TYPE_TEXT, sh.TYPE_PNG)
  first = agent.expect_request()
  agent.clipboard(first, b"" if first == sh.TYPE_TEXT else png)
  second = agent.expect_request()
  agent.clipboard(second, png if second == sh.TYPE_PNG else b"")
  check("host image: both types asked for", {first, second} == {sh.TYPE_TEXT, sh.TYPE_PNG}, "%d %d" % (first, second))
  shown = wait_for(lambda: "image/bitmap" in guest("vm_cliptool show", check=False)
                   and guest("vm_cliptool show", check=False))
  check("host image: guest has image/png and image/bitmap",
        shown and "image/png" in shown and "image/bitmap" in shown, repr(shown))
  guest("vm_cliptool get-image /tmp/vmclip.png")
  back = guest("cat /tmp/vmclip.png", binary=True)
  check("host image: bytes intact", back == png, "%d/%d bytes" % (len(back), len(png)))

  # 5. guest -> host image (as Haiku's apps copy one: an archived BBitmap)
  from PIL import Image
  local = os.path.join(root, "guest-image.png")
  Image.new("RGB", (40, 30), (10, 220, 40)).save(local)
  subprocess.run(ssh + ["cat > /tmp/guest-image.png"], input=open(local, "rb").read(), check=True)
  os.remove(local)
  guest("vm_cliptool set-image /tmp/guest-image.png")
  types = agent.expect_grab()
  check("guest image: grabbed as PNG", sh.TYPE_PNG in types, str(types))
  ctype, data = agent.request(sh.TYPE_PNG)
  ok = False
  try:
      image = Image.open(io.BytesIO(data))
      ok = image.size == (40, 30) and image.convert("RGB").getpixel((5, 5)) == (10, 220, 40)
  except Exception as error:
      data = repr(error).encode()
  check("guest image: a PNG of the picture", ctype == sh.TYPE_PNG and ok, "%d bytes" % len(data))

# 6. a file dropped onto the client's window
payload = os.urandom(300 * 1024 + 17)
name = "dropped file %d.bin" % os.getpid()
result = agent.send_file(7, name, payload)
check("file drop: success status", result == sh.XFER_SUCCESS, str(result))
md5 = guest("md5sum '/boot/home/Desktop/%s'" % name, check=False).split(" ")[0]
check("file drop: on the Desktop, intact", md5 == hashlib.md5(payload).hexdigest(), md5)

# 7. files copied on the host: promised on the clipboard, fetched on paste
os.makedirs(os.path.join(root, "share/1/folder/sub"))
files = {
    "share/1/héllo wörld.txt": "hello from the host\n".encode() * 100,
    "share/1/folder/a.txt": b"a" * 70000,
    "share/1/folder/sub/b.bin": os.urandom(2 * 1024 * 1024 + 3),
}
for path, content in files.items():
    with open(os.path.join(root, path), "wb") as f:
        f.write(content)
agent.grab(sh.TYPE_TEXT, sh.TYPE_FILE_LIST)
requested = []
for _ in range(2):
    ctype = agent.expect_request()
    requested.append(ctype)
    if ctype == sh.TYPE_FILE_LIST:
        agent.clipboard(ctype, b"copy\0/share/1/h\xc3\xa9llo w\xc3\xb6rld.txt\0/share/1/folder\0")
    else:
        agent.clipboard(ctype, b"file:///tmp/whatever")
check("host files: file list asked for first", requested[:1] == [sh.TYPE_FILE_LIST], str(requested))
shown = wait_for(lambda: "promised-files" in guest("vm_cliptool show", check=False)
                 and guest("vm_cliptool show", check=False))
check("host files: promised on the clipboard", bool(shown), repr(shown))
check("host files: nothing fetched before the paste",
      not any(m == "GET" and t.startswith("/share") for m, t in dav.requests), str(dav.requests))
guest("rm -rf /tmp/pastehere; mkdir /tmp/pastehere; vm_cliptool paste /tmp/pastehere")
want = {
    "héllo wörld.txt": hashlib.md5(files["share/1/héllo wörld.txt"]).hexdigest(),
    "folder/a.txt": hashlib.md5(files["share/1/folder/a.txt"]).hexdigest(),
    "folder/sub/b.bin": hashlib.md5(files["share/1/folder/sub/b.bin"]).hexdigest(),
}


def pasted():
    # (each file by name: RenkuOS's minimum image may have no find)
    have = {}
    for path in want:
        out = guest("md5sum '/tmp/pastehere/%s'" % path, check=False).strip()
        if out and not out.startswith("md5sum:"):
            have[path] = out.split()[0]
    return have


have = wait_for(lambda: pasted() == want and want, timeout=30) or pasted()
check("host files: pasted, intact", have == want, str(have))

# a second paste of the same files gets new names
guest("vm_cliptool paste /tmp/pastehere")
names = wait_for(lambda: "folder copy" in guest("ls /tmp/pastehere", check=False)
                 and guest("ls /tmp/pastehere", check=False), timeout=30)
check("host files: second paste beside the first", bool(names) and "héllo wörld copy.txt" in names, repr(names))

# 8. the folder the client shares, as /Mac (RenkuOS, arm64-patch 0086)
def host_file(name):
    try:
        with open(os.path.join(root, name), "rb") as f:
            return f.read()
    except OSError:
        return None


# (vm_agent's mount waits for the login's to end, 0096; under TCG both are slow)
mounted = wait_for(lambda: "there from the start" in guest("cat /Mac/shared-at-boot.txt", check=False),
                   timeout=180)
by_hand = False
if not mounted:
    # why: the bridge, a mount by hand, the syslog; then the tests go on with it
    print("      " + guest("ps | grep -i 'renku-mac-folder\\|userlandfs' | grep -v grep; "
                           "ls -ld /Mac /tmp/renku-mac-folder.lock 2>&1; "
                           "cat /tmp/renku-mac-folder.err /var/log/renku-mac-folder.log 2>&1; "
                           "netstat -n 2>/dev/null | grep 2284; "
                           "mkdir -p /Mac; mount -t userlandfs -p renku_macfs /Mac 2>&1; echo mount: $?; "
                           "grep -i 'macfs\\|userlandfs\\|shared folder\\|vm_agent' /var/log/syslog | tail -n 15",
                           check=False).replace("\n", "\n      "), flush=True)
    by_hand = "there from the start" in guest("cat /Mac/shared-at-boot.txt", check=False)
    if by_hand:
        print("      (mounted by hand: the bridge works, the mount at boot did not)", flush=True)
check("shared folder: /Mac shows the client's folder", mounted,
      guest("df; ls -la /Mac", check=False)[-600:])
if mounted or by_hand:
    with open(os.path.join(root, "from-host.txt"), "w") as f:
        f.write("written on the host\n")
    seen = wait_for(lambda: "from-host.txt" in guest("ls /Mac", check=False), timeout=20)
    check("shared folder: a file the host adds is listed", seen)
    check("shared folder: and read", guest("cat /Mac/from-host.txt", check=False) == "written on the host\n")

    b = files["share/1/folder/sub/b.bin"]
    md5 = guest("md5sum /Mac/share/1/folder/sub/b.bin", check=False).split(" ")[0]
    check("shared folder: a 2 MB file read whole, by ranges", md5 == hashlib.md5(b).hexdigest()
          and getattr(dav, "ranges", 0) > 0, "%s, %d ranges" % (md5, getattr(dav, "ranges", 0)))

    guest("printf 'written in RenkuOS\\n' > /Mac/from-guest.txt")
    got = wait_for(lambda: host_file("from-guest.txt") == b"written in RenkuOS\n", timeout=20)
    check("shared folder: a file written in RenkuOS reaches the host", got, repr(host_file("from-guest.txt")))

    guest("dd if=/dev/urandom of=/tmp/big.bin bs=65536 count=50 2>/dev/null && cp /tmp/big.bin /Mac/big.bin")
    want_md5 = guest("md5sum /tmp/big.bin").split(" ")[0]
    got = wait_for(lambda: host_file("big.bin") is not None
                   and hashlib.md5(host_file("big.bin")).hexdigest() == want_md5, timeout=30)
    check("shared folder: a 3 MB copy arrives intact", got,
          "%s vs %s" % (want_md5, hashlib.md5(host_file("big.bin") or b"").hexdigest()))
    check("shared folder: and reads back the same",
          guest("md5sum /Mac/big.bin", check=False).split(" ")[0] == want_md5)

    guest("mkdir /Mac/made && mv /Mac/from-guest.txt /Mac/made/moved.txt", check=False)
    got = wait_for(lambda: host_file("made/moved.txt") == b"written in RenkuOS\n"
                   and host_file("from-guest.txt") is None, timeout=20)
    check("shared folder: a folder made and a file moved into it", got)

    guest("rm /Mac/big.bin; rm -r /Mac/made", check=False)
    got = wait_for(lambda: host_file("big.bin") is None and not os.path.exists(os.path.join(root, "made")),
                   timeout=20)
    check("shared folder: deleted in RenkuOS, gone on the host", got)

print("vm_agent_test: %d failure(s)" % len(failures))
sys.exit(1 if failures else 0)
