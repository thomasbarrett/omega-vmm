#!/bin/sh
# A guest with one chip behind root port rp0 and its IOMMU, and its shell;
# Ctrl-A x quits.
# More arguments go to the chip's server:
#   examples/boot.sh nvme0 --trace nvme0.vcd
#   examples/boot.sh virtio_net0 --tap omega-tap0
cd "$(dirname "$0")/.."
PATH=$PWD/target/release:$PATH
chip=${1:-accel0}
[ $# -eq 0 ] || shift
sock=/tmp/omega-$chip-$$.sock
mkdir -p "build/$chip"
trap 'kill $(jobs -p) 2>/dev/null; rm -f "$sock"' EXIT

omega-$chip --pcie-link unix:"$sock" "$@" 2>"build/$chip/sim.log" &
omega-vmm --kernel build/vmlinuz --initramfs build/guest.cpio \
    --root-port id=rp0,iommu=on \
    --pcie-link addr=unix:"$sock",bus=rp0
