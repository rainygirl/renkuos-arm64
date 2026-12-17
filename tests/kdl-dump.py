#!/usr/bin/env python3
"""What a guest that stopped answering is waiting for, from its kernel
debugger: Alt-SysRq-D on QEMU's USB keyboard (QMP send-key) enters KDL,
whose output goes to the serial console, and the same keyboard types its
commands (the usb_keyboard debugger add-on reads it). "threads" lists every
thread with what it waits on; the threads waiting on a lock, and those of
the services a test talks to, get a stack trace ("bt").

If KDL does not come up, the keyboard's interrupt never got through either:
a guest that takes no interrupts at all, not one with its threads stuck.

  kdl-dump.py QMP_SOCKET SERIAL_LOG OUT [--only REGEX] [--resume]
      -> prints a summary; the rest is in the serial log
OUT: the debugger's session, as the serial console had it.
Commands go to the serial port when RENKU_SERIAL_INPUT names the socket
the launcher reads it from (KDL does not read the USB keyboard here);
the keyboard only enters KDL.
--only: a stack trace for the threads whose line in "threads" matches
REGEX, and for no others. --resume: the guest goes on afterwards
("continue"); without it, it stays in KDL, a test that runs this being
done with it.
"""
import json, os, re, socket, sys, threading, time

qmp_path, serial, out = sys.argv[1], sys.argv[2], sys.argv[3]
only = None
resume = "--resume" in sys.argv[3:]
if "--only" in sys.argv[3:]:
    only = re.compile(sys.argv[sys.argv.index("--only") + 1], re.I)

s = socket.socket(socket.AF_UNIX)
s.settimeout(30)
s.connect(qmp_path)
f = s.makefile("rw")
f.readline()


def send(obj):
    f.write(json.dumps(obj) + "\n")
    f.flush()
    while True:
        reply = json.loads(f.readline())
        if "return" in reply or "error" in reply:
            return reply


send({"execute": "qmp_capabilities"})


def keys(*qcodes, hold=150):
    send({"execute": "send-key", "arguments": {
        "keys": [{"type": "qcode", "data": q} for q in qcodes],
        "hold-time": hold}})
    time.sleep(0.25)


NAMES = {" ": "spc", "-": "minus", ".": "dot"}


console = None
if os.environ.get("RENKU_SERIAL_INPUT"):
    try:
        console = socket.socket(socket.AF_UNIX)
        console.connect(os.environ["RENKU_SERIAL_INPUT"])
    except OSError as error:
        print(f"KDL: no serial input ({error}); typing on the keyboard")
        console = None


def drain():
    # QEMU sends the console's output to the socket too: unread, it fills,
    # QEMU stops taking output, and KDL waits on the serial port for good
    # (soak run 49958631755: "threads" stopped after six characters). The
    # log file has it all; this only keeps the socket empty.
    while True:
        try:
            if not console.recv(65536):
                return
        except OSError:
            return


if console is not None:
    threading.Thread(target=drain, daemon=True).start()


def type_line(text):
    if console is not None:
        for ch in text + "\r":
            console.sendall(ch.encode())
            time.sleep(0.02)
        time.sleep(0.5)
        return
    for ch in text:
        if ch.isalnum():
            keys(ch.lower())
        elif ch in NAMES:
            keys(NAMES[ch])
    keys("ret")


def serial_size():
    try:
        return os.path.getsize(serial)
    except OSError:
        return 0


def serial_from(offset):
    with open(serial, "rb") as fh:
        fh.seek(offset)
        return fh.read().decode("utf-8", "replace")


def wait_for(offset, pattern, seconds):
    end = time.time() + seconds
    while time.time() < end:
        text = serial_from(offset)
        if re.search(pattern, text):
            return text
        time.sleep(1)
    return None


start = serial_size()
keys("alt", "sysrq", "d", hold=400)
if wait_for(start, r"kdebug>|Kernel Debugging Land|Keyboard Requested Halt", 60) is None:
    with open(out, "w") as fh:
        fh.write(serial_from(start).replace("\r", ""))
    print("KDL: did not come up within 60s -- the keyboard's interrupt did not get "
          "through either (no interrupts taken), or the USB stack is stuck")
    sys.exit(1)
print("KDL: up")

# (paging is the blue screen's, which this KDL has not: it is a command
# only there)
type_line("paging 0")
time.sleep(3)
mark = serial_size()
type_line("threads")
text = wait_for(mark, r"kdebug>\s*$", 240) or serial_from(mark)

# thread lines: "<address>  <id>  <state> ..." -- the id, the state and
# what it waits on, and the name at the end
waiting, named, cvars = [], [], []
mutexes = []
interesting = re.compile(r"balloon|page daemon|page writer|page scrubber|xhci|usb|"
                         r"net|sshd|webdavd|app_server|Deskbar|launch_daemon|"
                         r"package_daemon|registrar|block notifier|undertaker|"
                         r"low resource", re.I)
for line in text.splitlines():
    m = re.match(r"\s*0x[0-9a-f]+\s+(\d+)\s+(\S+)\s*(.*)$", line)
    if not m:
        continue
    tid, state, rest = m.groups()
    if only is not None:
        if only.search(line):
            named.append(tid)
        continue
    if state == "waiting" and re.search(r"\b(mutex|rwlock)\b", rest):
        waiting.append(tid)
        lock = re.search(r"\b(?:mutex|rwlock)\s+(0x[0-9a-f]+)", rest)
        if lock and lock.group(1) not in mutexes:
            mutexes.append(lock.group(1))
    elif interesting.search(rest):
        named.append(tid)
    elif state == "waiting" and rest.startswith("cvar"):
        cvars.append(tid)
print(f"KDL: threads listed; {len(waiting)} wait on a lock, {len(named)} named ones")

# who holds each lock waited on: its thread's stack trace comes first
holders = []
for lock in mutexes[:10]:
    mark = serial_size()
    type_line(f"mutex {lock}")
    text = wait_for(mark, r"kdebug>\s*$", 30) or serial_from(mark)
    holder = re.search(r"holder:\s+(-?\d+)", text)
    if holder and int(holder.group(1)) > 0 and holder.group(1) not in holders:
        holders.append(holder.group(1))
print(f"KDL: {len(mutexes)} locks waited on, held by {' '.join(holders) or 'none known'}")

for tid in holders:
    mark = serial_size()
    type_line(f"bt {tid}")
    wait_for(mark, r"kdebug>\s*$", 60)

for tid in [t for t in waiting + named + cvars if t not in holders][:100]:
    mark = serial_size()
    type_line(f"bt {tid}")
    wait_for(mark, r"kdebug>\s*$", 60)

if resume:
    type_line("continue")
    time.sleep(5)
    print("KDL: left; the guest goes on")
else:
    type_line("cpu")
    time.sleep(5)
with open(out, "w") as fh:
    fh.write(serial_from(start).replace("\r", ""))
print(f"KDL: done; its session is in {os.path.basename(out)}")
