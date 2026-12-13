#!/bin/sh
# The VMM's PCI Express fabric, with accel0 chips, as vmm/tests/fabric.sh
# boots it:
#   rp0 - sw0 -.0- PF with 2 VFs
#              '.1  (empty)
#   rp1           (empty)
# At each "e2e: step NAME" the host hot-plugs or unplugs, and this waits
# to see it: a chip into sw0.1, then into rp1 a switch with a chip in
# sw1.0, then another chip into sw1.1.
. /lib/e2e.sh

step() {
    echo "e2e: step $1"
}

# Waits up to 20 s for command $@ to succeed: hot-plug takes 5.
until_true() {
    i=0
    until "$@"; do
        i=$((i + 1))
        [ $i -lt 200 ] || fail "timed out waiting for: $*"
        sleep 0.1
    done
}

accels() {
    ls -d /sys/bus/pci/drivers/accel/0000:* 2>/dev/null | wc -l
}

has_accels() {
    [ "$(accels)" = "$1" ]
}

# Checks accel register access at PCI function $1.
accel_works() {
    sys=/sys/bus/pci/drivers/accel/$1
    echo "$2" > "$sys/scratch"
    expect "scratch of $1" "$(cat "$sys/scratch")" "$2"
}

# The one function below PCI device $1, if it is there.
below() {
    set -- "$1"/0000:??:??.?
    [ -e "$1" ] && echo "$1"
}

gone() {
    [ ! -e "$1" ]
}

root=/sys/devices/pci0000:00
rp0=$root/0000:00:02.0
rp1=$root/0000:00:03.0

expect "accel functions at boot" "$(accels)" 1
up=$(below "$rp0")
expect "upstream port" "$(cat "$up/device")" 0x0e02
set -- "$up"/0000:??:??.?
expect "downstream ports" $# 2
dp0=$1
dp1=$2
expect "downstream port" "$(cat "$dp1/device")" 0x0e03
pf=$(below "$dp0")
pf=${pf##*/}
expect "PF driver" "$(basename "$(readlink /sys/bus/pci/devices/$pf/driver)")" accel
accel_works "$pf" 0x11111111

dev=/sys/bus/pci/devices/$pf
expect "total VFs" "$(cat "$dev/sriov_totalvfs")" 2
echo 2 > "$dev/sriov_numvfs" || fail "enabling VFs"
until_true has_accels 3
vf1=$(basename "$(readlink "$dev/virtfn1")")
expect "VF 1" "$vf1" "${pf%.0}.2"
accel_works "$vf1" 0x22222222
accel_works "$pf" 0x33333333
echo 0 > "$dev/sriov_numvfs" || fail "disabling VFs"
until_true has_accels 1

step plug-sw0.1
until_true has_accels 2
hot=$(below "$dp1")
accel_works "${hot##*/}" 0x44444444
step unplug-sw0.1
until_true has_accels 1

step plug-rp1
until_true has_accels 2
up1=$(below "$rp1")
hot=$(below "$(echo "$up1"/0000:??:00.0)")
accel_works "${hot##*/}" 0x55555555
step plug-sw1.1
until_true has_accels 3
hot=$(below "$(echo "$up1"/0000:??:01.0)")
accel_works "${hot##*/}" 0x66666666
step unplug-rp1
until_true has_accels 1
until_true gone "$up1"
echo "e2e: ok   switch removed"
