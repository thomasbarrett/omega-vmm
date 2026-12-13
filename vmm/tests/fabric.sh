#!/bin/bash
# make vmm-e2e: boots accel0 chips on the fabric vmm/tests/e2e.sh describes
# and runs it in the guest, hot-plugging at each step it asks for.
set -euo pipefail

top=$(cd "$(dirname "$0")/../.." && pwd)
out=$top/build/vmm-e2e
run=$(mktemp -d /tmp/pcie.XXXXXX)
console=$out/console.log
mkdir -p "$out"
rm -f "$console"
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$run"' EXIT

for name in pf vf0 vf1 hot0 hot1 hot2; do
    "$top/target/release/vfio-user-accel0" --socket "$run/$name.sock" 2>"$out/$name.log" &
done
timeout 120 "$top/target/release/vmm" \
    --kernel "$top/build/vmlinuz" --initramfs "$top/build/guest.cpio" \
    --cmdline 'console=hvc0 panic=-1 run="sh /usr/share/e2e/vmm.sh"' \
    --api-socket "$run/vmm.sock" \
    --root-port id=rp0 --switch id=sw0,bus=rp0,ports=2 \
    --vfio-user "socket=$run/pf.sock,bus=sw0.0,vfs=$run/vf0.sock:$run/vf1.sock" \
    --root-port id=rp1 </dev/null > >(tee "$console") &
vm=$!

remote() {
    "$top/target/release/vmm-remote" --api-socket "$run/vmm.sock" "$@"
}

# Waits for the guest to reach step $1.
step() {
    until grep -q "e2e: step $1" "$console" 2>/dev/null; do
        kill -0 $vm 2>/dev/null || break
        sleep 0.1
    done
}

step plug-sw0.1
remote plug sw0.1 --vfio-user "socket=$run/hot0.sock"
step unplug-sw0.1
remote unplug sw0.1
step plug-rp1
remote plug rp1 --switch id=sw1,ports=2 --vfio-user "socket=$run/hot1.sock,bus=sw1.0"
step plug-sw1.1
remote plug sw1.1 --vfio-user "socket=$run/hot2.sock"
step unplug-rp1
remote ports
remote unplug --no-wait rp1    # the guest checks it, then powers off

status=0
wait $vm || status=$?
echo "device logs: $out/*.log; console log: $console" >&2
exit "$status"
