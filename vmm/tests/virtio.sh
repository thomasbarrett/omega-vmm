#!/bin/bash
# make vmm-e2e: the virtio chips' guest tests against the VMM's own
# virtio-blk and virtio-net, set up like the chips: a 1 MiB disk with serial
# 0001, and Ethernet on the multi-queue tap pcie-mq0. With 4 queue pairs
# and 2 vCPUs the guest uses 2, and only their tap queues may be attached.
set -euo pipefail

top=$(cd "$(dirname "$0")/../.." && pwd)
out=$top/build/vmm-virtio-e2e
run=$(mktemp -d /tmp/pcie.XXXXXX)
console=$out/console.log
tap=pcie-mq0
mkdir -p "$out"
rm -f "$console"
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$run"' EXIT

truncate -s 1M "$run/disk.img"
e2e=/usr/share/e2e
timeout 120 "$top/target/release/vmm" \
    --kernel "$top/build/vmlinuz" --initramfs "$top/build/guest.cpio" --cpus 2 \
    --cmdline "console=hvc0 panic=-1 run=\"sh $e2e/virtio_blk0.sh && sh $e2e/virtio_net0.sh && echo 'e2e: step pairs' && sleep 2\"" \
    --root-port id=rp0 --root-port id=rp1 \
    --disk "path=$run/disk.img,serial=0001,bus=rp0" \
    --net "tap=$tap,queues=4,bus=rp1" \
    </dev/null > >(tee "$console") &
vm=$!

until grep -q "e2e: step pairs" "$console" 2>/dev/null; do
    kill -0 $vm 2>/dev/null || break
    sleep 0.1
done
attached=$(find /sys/class/net/$tap/queues -name 'rx-*' | wc -l)

status=0
wait $vm || status=$?
if [ "$attached" = 2 ]; then
    echo "e2e: ok   tap queues attached = 2"
else
    echo "e2e: FAIL: tap queues attached: got $attached, want 2"
    status=1
fi
echo "console log: $console" >&2
exit "$status"
