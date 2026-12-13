#!/bin/sh
. /lib/e2e.sh

set -- /sys/bus/pci/drivers/nvme/0000:*
[ -e "$1" ] || fail "nvme did not bind to any device"
echo "e2e: ok   driver bound to ${1##*/}"

for _ in $(seq 50); do
    [ -b /dev/nvme0n1 ] && break
    sleep 0.1
done
[ -b /dev/nvme0n1 ] || fail "no /dev/nvme0n1"
ctrl=/sys/class/nvme/nvme0
# Unquoted, to drop the padding.
expect model "$(echo $(cat $ctrl/model))" "pcie nvme0"
expect serial "$(echo $(cat $ctrl/serial))" 0001
expect sectors "$(cat /sys/block/nvme0n1/size)" 2048
expect block "$(cat /sys/block/nvme0n1/queue/logical_block_size)" 512
disk_roundtrip /dev/nvme0n1
