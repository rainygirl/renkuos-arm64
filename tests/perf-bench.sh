#!/bin/bash
#
# How fast a running RenkuOS guest reads and writes its disks, downloads
# from the host and draws: the numbers Build ISO follows from build to build
# (tools/trend.py), next to boot time and memory.
#
#   tests/perf-bench.sh OUT.json
#
# Talks to the guest over SSH: as baron@127.0.0.1 on $SSH_PORT with the key
# $KEY (what tests/desktop-e2e.sh sets up, and sources this file after), or
# through a guest() function already defined. Writes OUT.json, one number
# per name, and prints them. A measurement that cannot be made is left out.
#
#   disk_boot_seq_mbs     the boot volume's device read, 1 MiB at a time
#   disk_boot_4k_mbs      the same, 4 KiB at a time (what a request costs)
#   disk_boot_4k_par_mbs  four readers at once, 4 KiB at a time (how many
#                         requests the disk has in flight)
#   disk_home_write_mbs   256 MiB written to the home folder and synced
#   files_ms              2000 empty files made, synced and deleted
#   net_down_mbs          a 256 MiB file downloaded from the host (QEMU's
#                         10.0.2.2) with curl
#   draw_ops              renku_drawbench's operations a second, when the
#                         image has it
#   cpus                  the guest's processors
#   idle_cpu_pct          the host CPU QEMU takes while the guest sits idle
#                         at its desktop, over 20 s, in percent of a core:
#                         what an idle RenkuOS costs the Mac (needs the
#                         launcher's process, $LAUNCHER, or $QEMU_PID)
#
# Raw device reads go past RenkuOS's file cache, not the host's: what they
# measure is the way from the guest to QEMU and back, not the host's disk.
set -u
OUT="${1:?usage: perf-bench.sh OUT.json}"

if ! declare -F guest >/dev/null; then
	: "${SSH_PORT:?SSH_PORT}" "${KEY:?KEY}"
	guest() {
		ssh -i "$KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no \
			-o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 \
			-o BatchMode=yes -p "$SSH_PORT" baron@127.0.0.1 "$@"
	}
fi

RESULTS=()
note() {	# $1 = name, $2 = value (an integer, else left out)
	case "$2" in ''|*[!0-9]*) echo "perf: $1: not measured" >&2; return ;; esac
	RESULTS+=("$1=$2")
	echo "perf: $1 = $2"
}

# A guest command's milliseconds, timed in the guest (date +%N)
GUEST_TIMED='t0=$(date +%s%N); eval "$1" >/dev/null 2>&1; t1=$(date +%s%N); echo $(( (t1 - t0) / 1000000 ))'
timed() { guest "bash -c '$GUEST_TIMED' timed $(printf '%q' "$1")" 2>/dev/null | tail -1; }
mbs() {	# $1 = bytes, $2 = ms -> MB/s
	[ -n "${2:-}" ] && [ "$2" -gt 0 ] 2>/dev/null && echo $(( $1 * 1000 / $2 / 1000000 ))
}

note cpus "$(guest 'sysinfo -cpu' 2>/dev/null | sed -n 's/^\([0-9][0-9]*\) .*/\1/p' | head -1)"

# The boot volume's device: df's Device column for /boot, its disk's raw
BOOT_DEV="$(guest 'df /boot' 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' | awk '$NF ~ /^\/dev\/disk\// {print $NF}' | head -1)"
case "$BOOT_DEV" in
	*/raw) BOOT_RAW="$BOOT_DEV" ;;
	/dev/disk/*) BOOT_RAW="${BOOT_DEV%/*}/raw" ;;
	*) BOOT_RAW="" ;;
esac
if [ -n "$BOOT_RAW" ]; then
	echo "perf: boot volume on $BOOT_RAW"
	# 0-256 MiB, then 256-320, then four 16 MiB parts past that
	ms="$(timed "dd if=$BOOT_RAW of=/dev/null bs=1M count=256")"
	note disk_boot_seq_mbs "$(mbs $((256 << 20)) "$ms")"
	ms="$(timed "dd if=$BOOT_RAW of=/dev/null bs=4k count=16384 skip=65536")"
	note disk_boot_4k_mbs "$(mbs $((64 << 20)) "$ms")"
	par="for i in 0 1 2 3; do dd if=$BOOT_RAW of=/dev/null bs=4k count=4096 skip=\$((81920 + i * 4096)) & done; wait"
	ms="$(timed "$par")"
	note disk_boot_4k_par_mbs "$(mbs $((64 << 20)) "$ms")"
fi

ms="$(timed 'dd if=/dev/zero of=/boot/home/.perf-bench bs=1M count=256 && sync')"
guest 'rm -f /boot/home/.perf-bench' 2>/dev/null
note disk_home_write_mbs "$(mbs $((256 << 20)) "$ms")"

note files_ms "$(timed 'rm -rf /boot/home/.perf-files && mkdir /boot/home/.perf-files && cd /boot/home/.perf-files && touch $(seq -f f%g 1 2000) && sync && cd .. && rm -r .perf-files && sync')"

# A download from the host, as the guest reaches it through QEMU
WWW="$(mktemp -d)"
head -c $((256 << 20)) /dev/urandom > "$WWW/f.bin"
WWW_PORT="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
python3 -I -m http.server "$WWW_PORT" --bind 127.0.0.1 --directory "$WWW" >/dev/null 2>&1 &
WWW_PID=$!
sleep 1
speed="$(guest "curl -s -m 120 -o /dev/null -w '%{speed_download}' http://10.0.2.2:$WWW_PORT/f.bin" 2>/dev/null)"
kill "$WWW_PID" 2>/dev/null; wait "$WWW_PID" 2>/dev/null
rm -rf "$WWW"
note net_down_mbs "$( [ -n "$speed" ] && echo $(( ${speed%%.*} / 1000000 )) )"

# Drawing, through app_server (arm64-patch 0124's renku_drawbench)
if guest 'test -x /bin/renku_drawbench' 2>/dev/null; then
	drawn="$(guest 'renku_drawbench' 2>/dev/null)"
	printf '%s\n' "$drawn" | grep -v '^total' | sed 's/^/perf: drawbench: /'
	note draw_ops "$(printf '%s\n' "$drawn" | sed -n 's/^total \([0-9][0-9]*\).*/\1/p')"
fi

# The host CPU QEMU takes while the guest is idle: its CPU time over 20 s
qemu_cpu_seconds() {	# $1 = a process, or one that started QEMU
	python3 -I - "$1" <<'PY'
import os, subprocess, sys
root = int(sys.argv[1])
ps = subprocess.run(["ps", "-A", "-o", "pid=,ppid=,comm="],
	capture_output=True, text=True).stdout.split("\n")
children, names = {}, {}
for line in ps:
	fields = line.split(None, 2)
	if len(fields) == 3:
		children.setdefault(int(fields[1]), []).append(int(fields[0]))
		names[int(fields[0])] = fields[2]
todo = [root]
while todo:
	pid = todo.pop()
	if "qemu-system" in names.get(pid, ""):
		break
	todo += children.get(pid, [])
else:
	sys.exit(1)
try:	# Linux: user and system time in clock ticks
	fields = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
	print((int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK"))
except OSError:	# macOS: [hh:]mm:ss.cc
	t = subprocess.run(["ps", "-o", "time=", "-p", str(pid)],
		capture_output=True, text=True).stdout.strip()
	seconds = 0.0
	for part in t.split(":"):
		seconds = seconds * 60 + float(part)
	print(seconds)
PY
}
QEMU_ROOT="${QEMU_PID:-${LAUNCHER:-}}"
if [ -n "$QEMU_ROOT" ] && before="$(qemu_cpu_seconds "$QEMU_ROOT")"; then
	sleep 20
	after="$(qemu_cpu_seconds "$QEMU_ROOT")" \
		&& note idle_cpu_pct "$(python3 -I -c "print(round(($after - $before) * 100 / 20))")"
fi

python3 -I - "$OUT" "${RESULTS[@]+"${RESULTS[@]}"}" <<'PY'
import json, sys
out, *pairs = sys.argv[1:]
json.dump({k: int(v) for k, v in (p.split("=", 1) for p in pairs)}, open(out, "w"))
PY
