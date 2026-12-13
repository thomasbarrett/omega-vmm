# /lib/e2e.sh in the guest, sourced by each chip's tests/e2e.sh.

fail() {
    echo "e2e: FAIL: $*"
    exit 1
}

expect() {
    [ "$2" = "$3" ] || fail "$1: got $2, want $3"
    echo "e2e: ok   $1 = $2"
}

# Sets dev to the chip's PCI function with vendor:device $1, and checks that
# driver $2 bound to it. Subsystem vendor 0x1234 tells it from the VMM's own.
pci_dev() {
    for dev in /sys/bus/pci/devices/*; do
        [ "$(cat "$dev/vendor"):$(cat "$dev/device"):$(cat "$dev/subsystem_vendor")" = "$1:0x1234" ] && break
        dev=
    done
    [ -n "$dev" ] || fail "no PCI device $1"
    expect driver "$(basename "$(readlink "$dev/driver")")" "$2"
}

# Writes 1 MiB to block device $1 and reads it back, then 5 sectors at
# sector 7, past the page cache.
disk_roundtrip() {
    mkdir -p /tmp
    dd if=/dev/urandom of=/tmp/disk bs=64k count=16 2>/dev/null
    dd if=/tmp/disk of="$1" bs=128k 2>/dev/null || fail "write"
    sync
    echo 3 > /proc/sys/vm/drop_caches
    dd if="$1" of=/tmp/back bs=128k 2>/dev/null || fail "read"
    cmp /tmp/disk /tmp/back || fail "read back differs from what was written"
    echo "e2e: ok   1 MiB written and read back"

    dd if=/tmp/disk of="$1" bs=512 seek=7 skip=3 count=5 2>/dev/null || fail "small write"
    sync
    echo 3 > /proc/sys/vm/drop_caches
    dd if="$1" of=/tmp/small bs=512 skip=7 count=5 2>/dev/null
    dd if=/tmp/disk of=/tmp/want bs=512 skip=3 count=5 2>/dev/null
    cmp /tmp/want /tmp/small || fail "unaligned write differs"
    echo "e2e: ok   5 sectors at sector 7"
}
