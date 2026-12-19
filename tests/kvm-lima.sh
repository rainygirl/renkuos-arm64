#!/bin/bash
#
# Runs the Linux host path of run-qemu-renku-arm64.sh under real KVM, on a
# Mac: GitHub's arm64 Linux runners have no /dev/kvm, so CI's linux-host job
# only ever runs TCG. Lima's vz driver gives an Ubuntu 24.04 arm64 VM nested
# virtualization (Apple M3 or later, macOS 15 or later) -- a /dev/kvm -- and
# in that VM, with QEMU from apt, as README's "Linux (arm64)" says:
#   - tests/boot-smoke.sh under KVM: the launcher's QEMU line has -accel kvm,
#     -cpu host and gic-version=host (and with KVM_TCG=1 the same boot again
#     under --tcg, for the time it takes);
#   - tests/desktop-e2e.sh under KVM (KVM_E2E=0 skips it);
#   - --bridged (KVM_BRIDGED=0 skips it): a bridge br0 of the VM's own (a
#     dummy port, and dnsmasq handing out leases on it), allowed in
#     /etc/qemu/bridge.conf; the guest's second NIC takes a lease there and
#     its sshd answers on that address.
#
#   tests/kvm-lima.sh path/to/renku-arm64-live.iso
#
# Nothing is installed on the Mac (limactl must be there already) and no
# Lima instance of anyone else's is listed or touched: the VM lives in its
# own LIMA_HOME under KVM_LIMA_DIR (default: a new temporary directory),
# forwards no port to the Mac, and is deleted at the end (KVM_LIMA_KEEP=1
# keeps it). KVM_LIMA_IMAGE: the Ubuntu cloud image (a URL or a local file;
# default Ubuntu's own 24.04 arm64 image). KVM_LIMA_CPUS / KVM_LIMA_MEMORY
# size the VM (4, 10GiB). The tests' logs end up in $KVM_LIMA_DIR/logs.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ISO="${1:?usage: tests/kvm-lima.sh path/to/renku-arm64-live.iso}"
ISO="$(cd "$(dirname "$ISO")" && pwd)/$(basename "$ISO")"
[ -f "$ISO" ] || { echo "no such ISO: $ISO" >&2; exit 1; }
[ "$(uname -s)/$(uname -m)" = Darwin/arm64 ] || { echo "skip  KVM through Lima: an Apple Silicon Mac only"; exit 0; }
command -v limactl >/dev/null 2>&1 || { echo "limactl not found (Lima 1.1 or later)" >&2; exit 2; }

KVM_LIMA_DIR="${KVM_LIMA_DIR:-$(mktemp -d)}"
mkdir -p "$KVM_LIMA_DIR/logs"
KVM_LIMA_DIR="$(cd "$KVM_LIMA_DIR" && pwd)"
export LIMA_HOME="$KVM_LIMA_DIR/lima"	# never the user's own ~/.lima
NAME=renku-kvm
LOGS="$KVM_LIMA_DIR/logs"
IMAGE="${KVM_LIMA_IMAGE:-https://cloud-images.ubuntu.com/releases/noble/release/ubuntu-24.04-server-cloudimg-arm64.img}"
case "$IMAGE" in /*|http*) ;; *) IMAGE="$(cd "$(dirname "$IMAGE")" && pwd)/$(basename "$IMAGE")" ;; esac

FAILED=0
fail() { echo "FAIL  $*"; FAILED=1; }
pass() { echo "ok    $*"; }

finish() {
	set +e
	if [ "${KVM_LIMA_KEEP:-0}" = 1 ]; then
		echo "kept: LIMA_HOME=$LIMA_HOME limactl shell $NAME"
	else
		limactl delete -f "$NAME" >/dev/null 2>&1
		rm -rf "$LIMA_HOME"
	fi
	echo "logs: $LOGS"
	[ "$FAILED" = 0 ] && echo "kvm lima test passed" || echo "kvm lima test FAILED"
	exit "$FAILED"
}
trap finish EXIT

# --- the VM -----------------------------------------------------------------
cat > "$KVM_LIMA_DIR/$NAME.yaml" <<EOF
vmType: vz
nestedVirtualization: true
cpus: ${KVM_LIMA_CPUS:-4}
memory: ${KVM_LIMA_MEMORY:-10GiB}
disk: 30GiB
images:
- location: "$IMAGE"
  arch: aarch64
mounts: []
containerd:
  system: false
  user: false
# the tests' forwarded ports stay in the VM, off the Mac
portForwards:
- guestPortRange: [1, 65535]
  proto: any
  ignore: true
provision:
- mode: system
  script: |
    #!/bin/bash
    set -eux
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    # README's Linux list, headless; python3-pil for desktop-e2e's screens,
    # dnsmasq for the bridge's leases
    apt-get install -y -qq qemu-system-arm qemu-efi-aarch64 qemu-utils \
      netcat-openbsd perl curl python3 python3-pil openssh-client dnsmasq-base bc
EOF
echo "--- starting an Ubuntu VM with nested virtualization ($LIMA_HOME)"
limactl start --tty=false --name "$NAME" "$KVM_LIMA_DIR/$NAME.yaml" >"$LOGS/limactl-start.log" 2>&1 \
	|| { tail -20 "$LOGS/limactl-start.log"; fail "limactl start"; exit 1; }
vm() { limactl shell --workdir / "$NAME" "$@"; }

kernel="$(vm uname -r)"
if vm test -e /dev/kvm; then
	pass "/dev/kvm in the VM (Linux $kernel, $(vm nproc) CPUs)"
else
	fail "no /dev/kvm in the VM (nested virtualization needs an M3 or later and macOS 15 or later)"
	exit 1
fi
# what a person does once (README): be in the kvm group
vm sudo usermod -aG kvm "$(vm id -un)"
vm sudo chmod 666 /dev/kvm	# this ssh session's groups predate the usermod

echo "--- copying this checkout and the ISO in"
(cd "$DIR" && git ls-files -co --exclude-standard -z | COPYFILE_DISABLE=1 tar --no-xattrs --null -T - -cf -) \
	| vm bash -c 'rm -rf ~/renku && mkdir -p ~/renku && tar -C ~/renku -xf -'
vm bash -c 'cat > ~/live.iso' < "$ISO"
vm qemu-system-aarch64 --version | head -1

# the QEMU line the launcher ran, from serial.log.qemu-args (run-qemu-renku-arm64.sh)
check_kvm() {	# $1 = what, $2 = the qemu-args file in the VM
	local args
	args="$(vm bash -c "cat $2" 2>/dev/null | tr '\n' ' ')"
	if grep -q -- '-accel kvm' <<<"$args" && grep -q -- '-cpu host' <<<"$args" \
			&& grep -q 'gic-version=host' <<<"$args"; then
		pass "$1: -accel kvm -cpu host -M $(grep -o 'virt,gic-version=[a-z0-9]*' <<<"$args" | head -1)"
	else
		fail "$1: not KVM with gic-version=host: $args"
	fi
}
# boot-smoke.sh in the VM, and the seconds from its start to three lines
# on the serial console: the boot volume mounted (the kernel up),
# app_server's desktop, Deskbar's first line (the desktop running).
# renku_webdavd's answer, boot-smoke's own measure, is polled every few
# seconds and comes before the desktop.
MARKS='bfs: mounted "RenkuOS"|app_server: desktop|Deskbar '
smoke() {	# $1 = kvm or tcg, $2... = environment for boot-smoke.sh
	local name="$1" NAME_UP; shift
	NAME_UP="$(tr a-z A-Z <<<"$name")"
	vm env "$@" MARKS="$MARKS" bash -c 'cd ~/renku && d=~/smoke-'"$name"' && t=~/'"$name"'.times
		rm -rf "$d" "$t" && mkdir -p "$d"
		( s=$(date +%s.%N); IFS="|"; set -- $MARKS
		  for m in "$@"; do
			until grep -aqF "$m" "$d/serial.log" 2>/dev/null; do
				sleep 0.2; [ "$(echo "$(date +%s) - ${s%.*} < 1800" | bc)" = 1 ] || exit 0
			done
			printf "%s %.1f\n" "$m" "$(echo "$(date +%s.%N) - $s" | bc)" >> "$t"
		  done ) &
		SMOKE_DIR="$d" tests/boot-smoke.sh ~/live.iso; r=$?; wait; exit $r' \
		>"$LOGS/boot-smoke-$name.log" 2>&1 \
		&& pass "boot-smoke under $NAME_UP" || fail "boot-smoke under $NAME_UP (see $LOGS/boot-smoke-$name.log)"
	grep -E '^(ok|FAIL) ' "$LOGS/boot-smoke-$name.log" | sed 's/^/      /'
	vm bash -c "cat ~/$name.times" > "$LOGS/$name.times" 2>/dev/null || true
}
mark() { awk -v m="$2" 'index($0, m) == 1 { print $NF }' "$LOGS/$1.times" 2>/dev/null; }
times() {	# one line per mark: the seconds under each of $@
	local m IFS='|' n
	for m in $MARKS; do
		printf '      %-22s' "$m"
		for n in "$@"; do printf ' %s %ss' "$(tr a-z A-Z <<<"$n")" "$(mark "$n" "$m")"; done
		echo
	done
}

# --- headless boot, under KVM (and TCG) ------------------------------------
echo "--- tests/boot-smoke.sh, KVM"
smoke kvm RENKU_TCG=0
check_kvm "boot-smoke" '~/smoke-kvm/serial.log.qemu-args'
GIC="$(vm bash -c 'grep -o "GICv[0-9]" /proc/interrupts | head -1' 2>/dev/null || true)"
[ -n "$GIC" ] && echo "      the VM's own interrupt controller: $GIC"
if [ "${KVM_TCG:-0}" = 1 ]; then
	echo "--- tests/boot-smoke.sh, TCG (for the time)"
	smoke tcg RENKU_TCG=1 BOOT_TIMEOUT=1800
	echo "      seconds from the launcher's start to the serial console's"
	times kvm tcg
else
	echo "      seconds from the launcher's start to the serial console's"
	times kvm
fi

# --- the desktop, under KVM -------------------------------------------------
if [ "${KVM_E2E:-1}" = 1 ]; then
	echo "--- tests/desktop-e2e.sh, KVM"
	vm bash -c 'cd ~/renku && E2E_DIR=~/e2e-kvm E2E_REQUIRE=1 tests/desktop-e2e.sh ~/live.iso' >"$LOGS/desktop-e2e-kvm.log" 2>&1 \
		&& pass "desktop-e2e under KVM" || fail "desktop-e2e under KVM (see $LOGS/desktop-e2e-kvm.log)"
	grep -E '^(ok|FAIL|skip) ' "$LOGS/desktop-e2e-kvm.log" | sed 's/^/      /'
	check_kvm "desktop-e2e" '~/e2e-kvm/serial.log.qemu-args'
fi

# --- --bridged ---------------------------------------------------------------
if [ "${KVM_BRIDGED:-1}" = 1 ]; then
	echo "--- --bridged, on a bridge of the VM's own"
	vm sudo bash -s >"$LOGS/bridge-setup.log" 2>&1 <<'EOF'
set -eux
ip link add br0 type bridge 2>/dev/null || true
ip link add renku-dummy0 type dummy 2>/dev/null || true
ip link set renku-dummy0 master br0
ip addr replace 192.168.77.1/24 dev br0
ip link set renku-dummy0 up
ip link set br0 up
mkdir -p /etc/qemu
grep -qx 'allow br0' /etc/qemu/bridge.conf 2>/dev/null || echo 'allow br0' >> /etc/qemu/bridge.conf
pkill -f 'dnsmasq.*renku-kvm' || true
dnsmasq --conf-file=/dev/null --interface=br0 --bind-interfaces --except-interface=lo \
  --dhcp-range=192.168.77.50,192.168.77.99,1h --dhcp-leasefile=/run/renku-kvm.leases \
  --pid-file=/run/renku-kvm-dnsmasq.pid --port=0
setcap -r /usr/lib/qemu/qemu-bridge-helper 2>/dev/null || true	# as Ubuntu ships it
EOF
	# Ubuntu's helper has neither setuid nor a capability: the launcher
	# must say what to do, not leave it to QEMU's "bridge helper failed"
	said="$(vm bash -c 'cd ~/renku && RENKU_ISO=~/live.iso RENKU_DISK=~/b0/vm.img RENKU_QMP=~/b0/qmp.sock RENKU_SERIAL=~/b0/serial.log RENKU_SSH_PORT=2580 RENKU_SHARE_PORT=2581 RENKU_SHARE=0 RENKU_RESUME=0 RENKU_MAC_FOLDER=0 timeout 60 ./run-qemu-renku-arm64.sh --live --headless --bridged 2>&1' || true)"
	if grep -q 'sudo setcap cap_net_admin+ep' <<<"$said"; then
		pass "--bridged with Ubuntu's helper as it comes: $(grep -- '--bridged:' <<<"$said" | head -1)"
	else
		fail "--bridged with Ubuntu's helper as it comes: $said"
	fi
	vm sudo setcap cap_net_admin+ep /usr/lib/qemu/qemu-bridge-helper	# what that says
	# run as the user, as README says: no sudo
	vm bash -s >"$LOGS/bridged.log" 2>&1 <<'EOF' && pass "--bridged: the guest's second NIC took a lease on br0 and its sshd answers there" || fail "--bridged (see $LOGS/bridged.log)"
set -u
cd ~/renku
D=~/bridged; rm -rf "$D"; mkdir -p "$D"
RENKU_ISO=~/live.iso RENKU_DISK="$D/vm.img" RENKU_QMP="$D/qmp.sock" RENKU_SERIAL="$D/serial.log" \
RENKU_SSH_PORT=2580 RENKU_SHARE_PORT=2581 RENKU_SHARE=0 RENKU_RESUME=0 RENKU_MAC_FOLDER=0 \
RENKU_RES=1280x800 RENKU_MEM=4096 RENKU_AUDIO=none \
	./run-qemu-renku-arm64.sh --live --headless --bridged >"$D/launcher.log" 2>&1 &
L=$!
ok=0; ip=""
for _ in $(seq 1 120); do
	kill -0 "$L" 2>/dev/null || break
	ip="$(awk '{print $3}' /run/renku-kvm.leases 2>/dev/null | head -1)"
	if [ -n "$ip" ] && nc -z -w 3 "$ip" 22 2>/dev/null; then ok=1; break; fi
	sleep 3
done
echo "lease: ${ip:-none}"
cat /run/renku-kvm.leases 2>/dev/null
[ "$ok" = 1 ] && echo "sshd answered on $ip:22"
kill -TERM "$L" 2>/dev/null
for _ in $(seq 1 120); do kill -0 "$L" 2>/dev/null || break; sleep 1; done
kill -0 "$L" 2>/dev/null && { echo "launcher still running"; kill -KILL "$L"; ok=0; }
echo "--- launcher"; cat "$D/launcher.log"
echo "--- qemu args"; cat "$D/serial.log.qemu-args" 2>/dev/null
grep -q 'bridge,id=n1,br=br0' "$D/serial.log.qemu-args" || ok=0
grep -q '^snapshot: ' "$D/launcher.log" || { echo "no clean shutdown"; ok=0; }
[ "$ok" = 1 ]
EOF
	grep -E '^(lease|sshd answered|bridged:)' "$LOGS/bridged.log" | sed 's/^/      /'
	check_kvm "--bridged" '~/bridged/serial.log.qemu-args'
	vm sudo bash -c 'kill "$(cat /run/renku-kvm-dnsmasq.pid)"' 2>/dev/null || true
fi

# --- logs out ------------------------------------------------------------------
vm bash -c 'cd ~ && tar -cf - smoke-*/*.log smoke-*/*.qemu-args e2e-kvm/*.log e2e-kvm/*.qemu-args e2e-kvm/*.json bridged/*.log bridged/*.qemu-args 2>/dev/null' \
	| tar -C "$LOGS" -xf - 2>/dev/null || true
