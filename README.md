# omega-vmm

[![CI](https://github.com/thomasbarrett/omega-vmm/actions/workflows/ci.yml/badge.svg)](https://github.com/thomasbarrett/omega-vmm/actions/workflows/ci.yml)

## 1. What is omega-vmm?

omega-vmm is an open source Virtual Machine Monitor (VMM) that runs on top
of KVM. It is written in Rust and built on the [rust-vmm](https://github.com/rust-vmm)
crates.

The project is built for hardware-software co-design. A guest sees a PCI
Express fabric built to the specification: root ports, switches, hot-plug
slots, SR-IOV, ACS and an IOMMU. That fabric is distributed: each device
runs in its own process and attaches to a port over a TLP link, a Unix
socket or TCP connection carrying TLPs, or over
[vfio-user](https://github.com/nutanix/libvfio-user/blob/master/docs/vfio-user.rst).
A device can be written in software, or in SystemVerilog and simulated with
Verilator, and the guest's unmodified Linux driver runs against either.
Both kinds pass the same conformance suites.

### Objectives

#### High level

- KVM, with a userspace device model and no legacy devices
- A PCI Express fabric that behaves like hardware: ECAM configuration,
  Type 1 bridges that route by bus number and memory window, and native
  hot-plug with an attention button
- Devices in separate processes, attached and detached while the guest runs
- RTL devices alongside software devices, under the same driver and tests
- Fast paravirtualized I/O: virtio-net and virtio-blk served by worker
  threads, with KVM ioeventfds and MSIs
- Control through flags, a JSON description of the VM, or a REST API

#### Architectures

x86-64.

#### Guest OS

64-bit Linux, booted directly from a kernel and initramfs.

## 2. Getting Started

### Host OS

Ubuntu 24.04 on x86-64, with KVM. Your user must be in the `kvm` group.

### Building from Source

```sh
sudo apt install $(cat apt-requirements.txt)
curl --proto '=https' -sSf https://sh.rustup.rs | sh
curl -LsSf https://astral.sh/uv/install.sh | sh

make all
```

`make all` downloads the toolchain and kernel that [`versions.env`](versions.env)
pins. It then builds `omega-vmm`, `omega-remote`, a device server for each RTL
device, and a busybox guest image, `build/guest.cpio`.

### Booting Linux

```sh
export PATH=$PWD/target/release:$PATH
omega-vmm --kernel build/vmlinuz --initramfs build/guest.cpio \
    --cpus 2 --memory 1G \
    --root-port id=rp0 --disk path=disk.img,bus=rp0
```

The console is on the terminal; Ctrl-A x quits. `omega-vmm` exits when the guest
powers off.

### Attaching a Device

A device server listens on a Unix socket or TCP port, and `--tlp` links it
to a port:

```sh
omega-virtio_blk0 --tlp unix:/tmp/blk.sock &
omega-vmm --kernel build/vmlinuz --initramfs build/guest.cpio \
    --root-port id=rp0 --tlp addr=unix:/tmp/blk.sock,bus=rp0
```

The same server speaks vfio-user with `--vfio-user PATH`, which
`omega-vmm --vfio-user socket=PATH` attaches.

`examples/boot.sh <device>` does both. [`examples/`](examples) also builds
an SR-IOV device behind a switch, a fabric of empty slots to hot-plug into,
and a VM from a JSON description.

### Pre-built Device Servers

Each [release](https://github.com/thomasbarrett/omega-vmm/releases) has
the RTL device servers as static executables,
`omega-<device>-x86_64-linux`. Over vfio-user they work with any client.
`gh attestation verify` confirms that this repository's CI built them.

## 3. PCI Express Fabric

`--root-port` and `--switch` build the hierarchy, and `bus=` places a switch
or device in a port. Every root port and every switch downstream port is a
hot-plug slot.

```sh
omega-vmm ... --api-socket /tmp/vmm.sock \
    --root-port id=rp0,iommu=on --root-port id=rp1 \
    --switch id=sw0,bus=rp0,ports=2 \
    --vfio-user socket=/tmp/pf.sock,bus=sw0.0,vfs=/tmp/vf0.sock:/tmp/vf1.sock \
    --net tap=tap0,bus=sw0.1
```

- **SR-IOV.** A device on a TLP link brings its own VFs, as `nvme0` does.
  Over vfio-user, a device given one socket per VF in `vfs=` becomes a
  physical function, with the SR-IOV and ARI capabilities.
- **IOMMU.** `iommu=on` puts a root port behind a virtio-iommu, which the
  guest learns of from an ACPI VIOT table. Every device below that port is
  translated, including hot-plugged devices and VFs. ACS on every port
  gives each function its own IOMMU group, so the guest can pass it to VFIO.
- **Hot-plug.** `omega-remote` plugs a device or a whole subtree into a slot,
  and unplugs it, while the guest runs:

```sh
omega-remote --api-socket /tmp/vmm.sock ports
omega-remote --api-socket /tmp/vmm.sock plug rp1 --tlp addr=tcp:sim-host:5000
omega-remote --api-socket /tmp/vmm.sock unplug rp1
omega-remote --api-socket /tmp/vmm.sock info > vm.json    # omega-vmm --config vm.json
```

The API is REST over a Unix socket. [`vmm/vmm/src/api.rs`](vmm/vmm/src/api.rs)
lists the endpoints.

## 4. Devices

| Device | Implementation |
| --- | --- |
| virtio-net | VMM: a tap with checksum and TSO offloads, mergeable receive buffers and multiple queues |
| virtio-blk | VMM: a file or block device through io_uring, with multiple queues |
| virtio-iommu | VMM: one per IOMMU-enabled root port |
| virtio-console | VMM: the guest's console |
| `virtio_net0` | RTL: virtio-net with an Ethernet port on a host tap |
| `virtio_blk0` | RTL: virtio-blk on 1 MiB of on-chip RAM |
| `nvme0` | RTL: an NVM Express 1.2 controller with a 1 MiB namespace, and 2 VFs with secondary controllers |
| `accel0` | RTL: an SR-IOV accelerator with an [out-of-tree driver](drivers/accel) |

Each RTL device is built on [`pcie_ep`](ip/pcie_ep), a PCIe endpoint, and
the virtio devices on [`virtio_pci`](ip/virtio_pci), the virtio transport.
A device server runs the Verilated design and connects its TLP interface
to the link, or to vfio-user. `--trace`
records a waveform, and `make CHIP=<device> wave` opens it.

## 5. Conformance

- [`ip/pcie_ep/src/conformance.rs`](ip/pcie_ep/src/conformance.rs) checks a
  PCIe endpoint at the TLP level: enumeration, BAR sizing, and which
  requests it completes and which it rejects as unsupported. Every RTL
  device runs it.
- [`ip/virtio_pci/src/suite`](ip/virtio_pci/src/suite) checks the
  requirements of [virtio 1.4](https://docs.oasis-open.org/virtio/virtio/v1.4/virtio-v1.4.html)
  for the PCI transport, split virtqueues, virtio-blk and virtio-net. Each
  test names the sections it covers. It runs against the RTL devices and
  against the VMM's own devices.
- End-to-end tests boot Linux with every device behind an IOMMU and check
  each one through its driver. They include a userspace virtio-blk driver
  that runs over iommufd.

```sh
make test                      # RTL, conformance and VMM tests, no VM
make e2e CHIP=virtio_net0      # boot a guest and test one device
make vmm-e2e                   # SR-IOV, hot-plug and the VMM's devices
```

## 6. Status

omega-vmm is under active development, and its flags and API may change.

- Guests boot directly from a kernel and initramfs. There is no firmware.
- There is no snapshot, restore or live migration.
- Over vfio-user, a device is its PF alone.

## 7. Relationship with rust-vmm

omega-vmm uses the rust-vmm crates for KVM (`kvm-ioctls`, `kvm-bindings`),
guest memory (`vm-memory`), kernel loading (`linux-loader`), virtqueues
(`virtio-queue`), ACPI tables (`acpi_tables`) and vfio-user (`vfio_user`).
The PCI Express fabric, the virtio devices and the IOMMU are its own.

## 8. Community

See [CONTRIBUTING.md](CONTRIBUTING.md). omega-vmm is released under the
[MIT License](LICENSE). The out-of-tree Linux driver is dual-licensed
GPL-2.0 OR MIT.
