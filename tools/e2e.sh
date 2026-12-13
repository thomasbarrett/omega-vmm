#!/bin/bash
# Boots a guest with CHIP behind root port rp0, runs the chip's tests/e2e.sh
# there and exits with its status. More arguments go to the chip's server;
# SIM, if set, is the server instead of target/release/vfio-user-CHIP.
set -euo pipefail

chip=${1:?usage: $0 <chip> [server flags...]}
shift
top=$(cd "$(dirname "$0")/.." && pwd)
out=$top/build/$chip
sim=${SIM:-$top/target/release/vfio-user-$chip}
sock=$(mktemp -u "/tmp/pcie-$chip.XXXXXX.sock")
mkdir -p "$out"
trap 'kill $(jobs -p) 2>/dev/null || true; rm -f "$sock"' EXIT

"$sim" --socket "$sock" "$@" 2>"$out/sim.log" &
status=0
timeout 120 "$top/target/release/vmm" \
    --kernel "$top/build/vmlinuz" --initramfs "$top/build/guest.cpio" \
    --cmdline "console=hvc0 panic=-1 run=\"sh /usr/share/e2e/$chip.sh\"" \
    --root-port id=rp0 --vfio-user "socket=$sock,bus=rp0" \
    </dev/null | tee "$out/console.log" || status=$?
echo "device log: $out/sim.log; console log: $out/console.log" >&2
[[ $status -ne 124 ]] || echo "timed out" >&2
exit "$status"
