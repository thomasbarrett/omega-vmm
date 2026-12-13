#!/bin/sh
. /lib/e2e.sh

set -- /sys/bus/pci/drivers/accel/0000:*
[ -e "$1" ] || fail "accel did not bind to any device"
sys=$1
echo "e2e: ok   driver bound to ${sys##*/}"
expect version "$(cat "$sys/version")" 0x00010000

echo 0xcafef00d > "$sys/scratch"
expect scratch "$(cat "$sys/scratch")" 0xcafef00d

echo 1234 > "$sys/op_a"
echo 4321 > "$sys/op_b"
expect sum "$(cat "$sys/sum")" 0x000015b3

c0=$(cat "$sys/cycles")
c1=$(cat "$sys/cycles")
[ $((c1)) -gt $((c0)) ] || fail "cycles did not advance ($c0 -> $c1)"
echo "e2e: ok   cycles $c0 -> $c1"
