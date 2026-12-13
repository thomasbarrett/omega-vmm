# pcie-sim

[![CI](https://github.com/thomasbarrett/pcie-sim/actions/workflows/ci.yml/badge.svg)](https://github.com/thomasbarrett/pcie-sim/actions/workflows/ci.yml)

SystemVerilog PCIe devices under a real Linux guest. Each chip is simulated
with Verilator and served over vfio-user to `vmm`, a KVM VMM with a PCI
Express hierarchy, so the guest's unmodified kernel drivers run against the
RTL.

## Quick start

On Ubuntu 24.04, x86_64, with KVM:

```sh
sudo apt install $(cat apt-requirements.txt)
curl --proto '=https' -sSf https://sh.rustup.rs | sh
curl -LsSf https://astral.sh/uv/install.sh | sh
sudo usermod -aG kvm $USER    # then log in again

make all
examples/boot.sh accel0
```

`make all` downloads the Verilator and kernel that [`versions.env`](versions.env)
pins, and builds `vmm`, `vmm-remote`, a device server for every chip, and the
guest image. `examples/boot.sh` starts the accel0 server and a guest with it
behind a root port, and gives you the guest's shell; Ctrl-A x quits.

## How it works

```
 guest Linux       driver (accel.ko), lspci
      │ config + MMIO accesses
 vmm/              KVM; PCI Express hierarchy: root ports, switches, hot-plug, SR-IOV
      │ vfio-user socket
 crates/bridge     vfio-user server → root complex → TLPs
      │ 32-bit TLP stream (valid/ready, sop/eop)
 chips/*           Verilated chip: pcie_ep IP + register block + logic
```

Every config and MMIO access the guest makes reaches the chip as a TLP, and
the chip's own requests reach guest memory and raise interrupts.

## Running a VM

A chip's server listens on a socket, and `vmm` attaches it:

```sh
export PATH=$PWD/target/release:$PATH
vfio-user-accel0 --socket /tmp/accel0.sock &
vmm --kernel build/vmlinuz --initramfs build/guest.cpio \
    --root-port id=rp0 --vfio-user socket=/tmp/accel0.sock,bus=rp0
```

`vmm` waits briefly for a server that is still starting. Each server takes
one VM and exits when it goes away.

[`examples/`](examples) has the common setups:

| Script | |
| --- | --- |
| [`boot.sh CHIP`](examples/boot.sh) | one chip behind a root port; more arguments go to its server |
| [`sriov.sh`](examples/sriov.sh) | an SR-IOV PF with two VFs behind a switch |
| [`hotplug.sh`](examples/hotplug.sh) | empty slots to plug chips into with `vmm-remote` |
| [`config.sh`](examples/config.sh) | the VM described by [`vm.json`](examples/vm.json) |

### The guest

`build/guest.cpio` is busybox with every chip's kernel modules, which it
loads at boot, and every chip's tests in `/usr/share/e2e`. `run=` on the
kernel command line runs a command instead of a shell, and `vmm` exits with
its status:

```sh
vmm ... --cmdline 'console=hvc0 run="sh /usr/share/e2e/accel0.sh"'
```

Later `--initramfs` archives add files or replace earlier ones, such as your
build of a driver:

```sh
mkdir -p over/lib/modules && cp accel.ko over/lib/modules/
(cd over && find . | ../build/bin/busybox cpio -o -H newc) > over.cpio
vmm ... --initramfs build/guest.cpio --initramfs over.cpio
```

## Chips

| Chip | Device | Guest driver |
| --- | --- | --- |
| `accel0` | a few registers and an adder | [`drivers/accel`](drivers/accel) |
| `nvme0` | NVM Express 1.2 controller, 1 MiB namespace in RTL RAM | `nvme` |
| `virtio_blk0` | virtio 1.2 block device, 1 MiB disk in RTL RAM | `virtio_blk` |
| `virtio_net0` | virtio 1.2 network device, Ethernet port on a host tap | `virtio_net` |

Two `virtio_net0` guests share a network with the host at 10.0.0.1:

```sh
tools/tap-pair.sh
examples/boot.sh virtio_net0 --tap pcie-tap0    # in one terminal
examples/boot.sh virtio_net0 --tap pcie-tap1    # in another
```

## The VMM's own devices

Beside the chips, `vmm` has its own virtio-net and virtio-blk, which run
the chips' virtio tests too and are fast: a worker thread per queue,
notified by KVM ioeventfds. `--net` is a tap with checksum and TSO
offloads, mergeable receive buffers and, given a multi-queue tap such as
`tools/tap-pair.sh`'s `pcie-mq0`, `queues=` queue pairs; `--disk` is a raw image read and written through
io_uring.

```sh
vmm ... --root-port id=rp0 --root-port id=rp1 \
    --net tap=pcie-tap0,bus=rp0 --disk path=disk.img,serial=0001,bus=rp1
```

## PCI Express hierarchy

`--root-port` and `--switch` build a tree, and `bus=` puts a switch or chip
in one of its ports. Every root port and switch downstream port is a hot-plug
slot, and a chip given one socket per VF in `vfs=` is an SR-IOV PF:

```sh
vmm ... --api-socket /tmp/vmm.sock \
    --root-port id=rp0 --root-port id=rp1 \
    --switch id=sw0,bus=rp0,ports=2 \
    --vfio-user socket=/tmp/pf.sock,bus=sw0.0,vfs=/tmp/vf0.sock:/tmp/vf1.sock
```

`vmm-remote` drives a running VM over its API socket:

```sh
vmm-remote --api-socket /tmp/vmm.sock ports
vmm-remote --api-socket /tmp/vmm.sock plug sw0.1 --vfio-user socket=/tmp/hot.sock
vmm-remote --api-socket /tmp/vmm.sock plug rp1 --switch id=sw1,ports=2 \
    --vfio-user socket=/tmp/hot2.sock,bus=sw1.0
vmm-remote --api-socket /tmp/vmm.sock unplug rp1
vmm-remote --api-socket /tmp/vmm.sock info > vm.json    # vmm --config vm.json boots it again
```

The API is REST, so `curl --unix-socket /tmp/vmm.sock localhost/v1/ports`
works too; [`vmm/src/api.rs`](vmm/src/api.rs) lists the endpoints.
`vmm --help` and `vmm-remote --help` list the rest.

## Debugging

```sh
examples/boot.sh nvme0 --trace build/nvme0/trace.vcd    # record a waveform...
make CHIP=nvme0 wave                                    # ...and open it
RUST_LOG=debug examples/boot.sh accel0                  # every TLP, in build/accel0/sim.log
```

## Tests

```sh
make test                  # RTL and bridge tests, no VM
make e2e CHIP=nvme0        # boot a guest and run the chip's tests/e2e.sh
make vmm-e2e               # SR-IOV and hot-plug through switches; the VMM's virtio
make check CHIP=nvme0      # lint, generated files, synthesis, tests, e2e
```

`make` lists every target.

## Without building

Each [release](https://github.com/thomasbarrett/pcie-sim/releases) has
`vfio-user-<chip>-x86_64-linux`, a chip's server as a static executable that
any vfio-user client can use, such as cloud-hypervisor:

```sh
curl -fLo vfio-user-accel0 https://github.com/thomasbarrett/pcie-sim/releases/latest/download/vfio-user-accel0-x86_64-linux
chmod +x vfio-user-accel0
./vfio-user-accel0 --socket /tmp/accel0.sock &
cloud-hypervisor ... --memory size=512M,shared=on --user-device socket=/tmp/accel0.sock
```

`gh attestation verify vfio-user-accel0-x86_64-linux -R thomasbarrett/pcie`
checks that this repo's CI built it.

## Layout

```
chips/<chip>/   a design with its own PCI Device ID: RTL, <chip>.rdl, its
                model and vfio-user server, tests/, kernel-modules
ip/             RTL shared by chips: pcie_ep, virtio_pci (with the virtio
                tests the VMM's devices run too), spram
drivers/        out-of-tree Linux kernel modules
crates/         bridge (root complex, vfio-user server), spec (register
                layouts), tap, verilate (Verilated models as Rust types)
vmm/            the KVM VMM and vmm-remote
guest/          the guest's init and e2e helpers
examples/       scripts that boot a VM with chips
tools/          downloads, guest image, e2e runner, codegen, synthesis
```

Code moves from a chip to `ip/` or `drivers/` when a second chip needs it.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). The kernel driver is dual-licensed GPL-2.0 OR MIT, so it can
use the kernel's GPL-only symbols.
