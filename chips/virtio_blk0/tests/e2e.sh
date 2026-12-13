#!/bin/sh
. /lib/e2e.sh

pci_dev 0x1af4:0x1042 virtio-pci
set -- "$dev"/virtio*/block/*
[ -e "$1" ] || fail "no block device"
disk=${1##*/}
expect sectors "$(cat /sys/block/"$disk"/size)" 2048
expect serial "$(cat /sys/block/"$disk"/serial)" 0001
expect cache "$(cat /sys/block/"$disk"/queue/write_cache)" "write back"
disk_roundtrip /dev/"$disk"
