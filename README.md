# omega-vmm

[![CI](https://github.com/thomasbarrett/pcie-sim/actions/workflows/ci.yml/badge.svg)](https://github.com/thomasbarrett/pcie-sim/actions/workflows/ci.yml)

PCIe devices written in SystemVerilog, run under a real Linux guest. Each
chip is simulated with Verilator and served over vfio-user to `vmm`, a KVM
VMM with a PCI Express hierarchy, so the guest's unmodified drivers
(`nvme`, `virtio_blk`, `virtio_net`, or one of ours) run against the RTL.

| Chip | Device | Guest driver |
| --- | --- | --- |
| `accel0` | a few registers and an adder, with SR-IOV | [`drivers/accel`](drivers/accel) |
| `nvme0` | NVM Express 1.2 controller, 1 MiB namespace in RTL RAM | `nvme` |
| `virtio_blk0` | virtio-blk, 1 MiB disk in RTL RAM | `virtio_blk` |
| `virtio_net0` | virtio-net, Ethernet port on a host tap | `virtio_net` |

`vmm` also has virtio-blk and virtio-net of its own, which run no RTL and
are fast. They and the virtio chips pass one virtio 1.4 conformance suite.

## Quick start

On Ubuntu 24.04, x86_64, with KVM:

```sh
sudo apt install $(cat apt-requirements.txt)
curl --proto '=https' -sSf https://sh.rustup.rs | sh
curl -LsSf https://astral.sh/uv/install.sh | sh
sudo usermod -aG kvm $USER    # then log in again

make all
examples/boot.sh virtio_blk0
```

`make all` downloads the Verilator and kernel that [`versions.env`](versions.env)
pins, and builds `vmm`, `vmm-remote`, a device server for every chip, and the
guest image. `examples/boot.sh CHIP` starts the chip's server and a guest
with the chip behind a root port, and gives you the guest's shell, where the
disk is `/dev/vda`. Ctrl-A x quits.

## How it works

```
 guest Linux       virtio_blk, virtio_net, nvme, accel.ko
      │ config and MMIO accesses
 vmm/              KVM; PCI Express hierarchy: root ports, switches, hot-plug, SR-IOV
      │ vfio-user socket
 sim/              vfio-user server → root complex → TLPs
      │ 32-bit TLP stream (valid/ready, sop/eop)
 chips/*           Verilated chip: pcie_ep IP, register block, device logic
```

Every config and MMIO access the guest makes reaches the chip as a TLP. The
chip's own memory requests reach guest memory, and its MSI-X writes become
guest interrupts.

## Virtio

The virtio chips share [`ip/virtio_pci`](ip/virtio_pci): the virtio PCI
transport in RTL (common configuration, notification, ISR and device
configuration structures, and the configuration access window) and split
virtqueues. The chip adds the device.

`virtio_blk0` serves block requests from 1 MiB of RTL RAM: reads, writes,
flushes and the device ID, with a 128-entry queue and up to 126 data
segments a request. Anything else gets `VIRTIO_BLK_S_UNSUPP`.

```sh
examples/boot.sh virtio_blk0
```

`virtio_net0` moves frames between its virtqueues and an Ethernet port,
which its server connects to a host tap. [`tools/tap-pair.sh`](tools/tap-pair.sh)
makes taps `omega-tap0` and `omega-tap1` on a bridge where the host is
10.0.0.1, so two guests share a network with the host:

```sh
tools/tap-pair.sh
examples/boot.sh virtio_net0 --tap omega-tap0    # in one terminal
examples/boot.sh virtio_net0 --tap omega-tap1    # in another
```

In each guest, `ip link set eth0 up && ip addr add 10.0.0.2/24 dev eth0`
(10.0.0.3 in the other), then ping the host and each other.

### The VMM's own devices

`--disk` and `--net` give a guest virtio devices that `vmm` implements
itself. A worker thread serves each queue, kicked by a KVM ioeventfd and
interrupting through `KVM_SIGNAL_MSI`, so no I/O leaves the kernel to reach
it.

```sh
vmm ... --root-port id=rp0 --root-port id=rp1 \
    --disk path=disk.img,serial=0001,bus=rp0 \
    --net tap=omega-tap0,bus=rp1
```

|  | Chips | `vmm` |
| --- | --- | --- |
| virtio-blk | 1 MiB of RTL RAM; flush and segment limit | `path=` file or block device through io_uring; flush, segment limit, `readonly=on`, `queues=N` request queues, `serial=` |
| virtio-net | a tap through the server's `--tap` | `tap=`; checksum and TSO offloads both ways, mergeable receive buffers, `mac=`, link status, and `queues=N` pairs on a multi-queue tap such as `omega-mq0` |
| either | split rings | split rings with indirect descriptors and event index |

With `queues=N` the guest picks how many queue pairs to use through the
control queue, and only those pairs' tap queues stay attached, so the tap
spreads received frames over queues someone reads.

### Conformance

`ip/virtio_pci`'s Rust tests drive a device as a virtio driver would, and
check the requirements of [virtio 1.4](https://docs.oasis-open.org/virtio/virtio/v1.4/virtio-v1.4.html)
that apply to it, each test naming its sections:

- [`transport.rs`](ip/virtio_pci/src/suite/transport.rs): PCI IDs, capabilities,
  common configuration, feature negotiation, status, MSI-X vectors, ISR
  status, reset, and `DEVICE_NEEDS_RESET`.
- [`ring.rs`](ip/virtio_pci/src/suite/ring.rs): split virtqueues, from what the
  device may write to index wrap, notification suppression, indirect
  tables and malformed rings.
- [`blk.rs`](ip/virtio_pci/src/suite/blk.rs) and [`net.rs`](ip/virtio_pci/src/suite/net.rs):
  each device type's configuration, request and header framing, errors
  and features.

The same tests run against the Verilated chips (`chips/virtio_*/tests/virtio.rs`),
virtio_blk0 also over its vfio-user server, and the VMM's devices
(`vmm/virtio/src/tests.rs`), each told what disk it serves and reaching the
driver's memory at other addresses, as an IOMMU would put it. Where a
device does not offer an optional feature, the test checks that it refuses
it. [`platform.rs`](ip/virtio_pci/src/suite/platform.rs) asks one thing beyond
the spec: as PCIe devices whose DMA the platform translates, all of them
require `VIRTIO_F_ACCESS_PLATFORM`. The virtio chips' guest tests run
against both too.

## Running a VM

A chip's server listens on a socket, and `vmm` attaches it:

```sh
export PATH=$PWD/target/release:$PATH
vfio-user-virtio_net0 --socket /tmp/net.sock --tap omega-tap0 &
vmm --kernel build/vmlinuz --initramfs build/guest.cpio \
    --root-port id=rp0 --vfio-user socket=/tmp/net.sock,bus=rp0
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
loads at boot, and the end-to-end tests, `e2e-guest`, a static binary built
from [`e2e/guest/`](e2e/guest). `run=` on the kernel command line runs a command
instead of a shell, and `vmm` exits with its status:

```sh
vmm ... --cmdline 'console=hvc0 run="e2e-guest virtio-blk --serial 0001 --sectors 2048"'
```

Later `--initramfs` archives add files or replace earlier ones, such as your
build of a driver:

```sh
mkdir -p over/lib/modules && cp accel.ko over/lib/modules/
(cd over && find . | ../build/bin/busybox cpio -o -H newc) > over.cpio
vmm ... --initramfs build/guest.cpio --initramfs over.cpio
```

## PCI Express hierarchy

`--root-port` and `--switch` build a tree, and `bus=` puts a switch or
device in one of its ports. Every root port and switch downstream port is a
hot-plug slot, and a chip given one socket per VF in `vfs=` is an SR-IOV PF:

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
works too; [`vmm/vmm/src/api.rs`](vmm/vmm/src/api.rs) lists the endpoints.
`vmm --help` and `vmm-remote --help` list the rest.

### IOMMU

`iommu=on` puts a root port behind a virtio-iommu, which an ACPI VIOT table
tells the guest of. Everything below the port, hot-plugged or a VF, has
its DMA translated, and ACS on every port gives each function an IOMMU
group of its own, so the guest can hand it to VFIO:

```sh
vmm ... --root-port id=rp0,iommu=on --vfio-user socket=/tmp/blk.sock,bus=rp0
```

The virtio-iommu does not remap interrupts, so in the guest VFIO needs
`allow_unsafe_interrupts=1`, a parameter of `iommufd` and of
`vfio_iommu_type1`. `e2e-guest virtio-blk` drives virtio-blk through
iommufd from user space, to see the device reach only what is mapped.

## Debugging

```sh
examples/boot.sh virtio_blk0 --trace build/virtio_blk0/trace.vcd    # record a waveform...
make CHIP=virtio_blk0 wave                                          # ...and open it
RUST_LOG=debug examples/boot.sh virtio_blk0    # every TLP, in build/virtio_blk0/sim.log
```

## Tests

```sh
make test                        # RTL, simulator, conformance and VMM tests; no VM
make e2e CHIP=virtio_net0        # boot a guest and run e2e-guest virtio-net
make vmm-e2e                     # SR-IOV and hot-plug; the VMM's virtio devices
make check CHIP=virtio_net0      # lint, generated files, synthesis, tests, e2e
```

Both boot guests with `target/release/e2e` ([`e2e/runner`](e2e/runner)),
every chip behind an IOMMU, and need the taps `tools/tap-pair.sh` makes.
`make` lists every target.

## Without building

Each [release](https://github.com/thomasbarrett/pcie-sim/releases) has
`vfio-user-<chip>-x86_64-linux`, a chip's server as a static executable that
any vfio-user client can use, such as cloud-hypervisor:

```sh
curl -fLo vfio-user-virtio_blk0 https://github.com/thomasbarrett/pcie-sim/releases/latest/download/vfio-user-virtio_blk0-x86_64-linux
chmod +x vfio-user-virtio_blk0
./vfio-user-virtio_blk0 --socket /tmp/blk.sock &
cloud-hypervisor ... --memory size=512M,shared=on --user-device socket=/tmp/blk.sock
```

`gh attestation verify vfio-user-virtio_blk0-x86_64-linux -R thomasbarrett/pcie-sim`
checks that this repo's CI built it.

## Layout

```
chips/<chip>/   a design with its own PCI Device ID: RTL, <chip>.rdl, its
                vfio-user server, tests/, kernel-modules
ip/             RTL shared by chips: pcie_ep (the PCIe endpoint),
                virtio_pci (the virtio transport and virtqueues, and the
                conformance suite with the driver it runs), spram
drivers/        out-of-tree Linux kernel modules
crates/         what hosts and devices share: spec (PCI registers),
                virtio-spec, host (a function as a test drives it), tap
sim/            pcie-sim (a chip's model in a simulated root complex),
                vfio-user-chip (its server), verilate (Verilated models
                as Rust types)
vmm/            the KVM VMM: api (the VM as JSON, and vmm-remote), pci,
                virtio and vfio-user (its devices), vmm (KVM and the rest)
e2e/            protocol (what a guest tells the host), guest (its init,
                and e2e-guest: a check for each class of device), runner
                (e2e, which boots guests to run them)
examples/       scripts that boot a VM with chips
tools/          downloads, guest image, codegen, synthesis
```

Code moves from a chip to `ip/` or `drivers/` when a second chip needs it.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). The kernel driver is dual-licensed GPL-2.0 OR MIT, so it can
use the kernel's GPL-only symbols.
