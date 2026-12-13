#!/bin/sh
. /lib/e2e.sh

# Replies from the host end of the tap to `ping -c "$@"`.
replies() {
    ping -c "$@" 10.0.0.1 | sed -n 's/.*, \([0-9]*\) packets received.*/\1/p'
}

pci_dev 0x1af4:0x1041 virtio-pci
set -- "$dev"/virtio*/net/*
[ -e "$1" ] || fail "no network interface"
ifc=${1##*/}
ip link set "$ifc" up || fail "link up"
ip addr add 10.0.0.2/24 dev "$ifc" || fail "address"

expect "replies to 3 pings" "$(replies 3 -W 5)" 3
expect "replies to 3 full-size pings" "$(replies 3 -W 5 -s 1472)" 3
expect "replies to 50 quick pings" "$(replies 50 -W 5 -i 0.01 -s 200)" 50
