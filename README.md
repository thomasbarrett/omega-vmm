# omega-vmm

[![CI](https://github.com/thomasbarrett/omega-vmm/actions/workflows/ci.yml/badge.svg)](https://github.com/thomasbarrett/omega-vmm/actions/workflows/ci.yml)

A virtual machine monitor for Linux guests on KVM, in Rust, built on
[rust-vmm](https://github.com/rust-vmm) crates. x86-64.

```sh
omega-vmm --kernel bzImage --initramfs root.cpio --cpus 4 --memory 2G \
    --disk path=disk.img --net tap=tap0 --vsock cid=3,socket=/tmp/vm.sock
```

## Features

- **Boot**: a bzImage and initramfs, booted directly; hardware-reduced
  ACPI.
- **CPUs and memory**: sockets, dies, cores and threads; NUMA nodes with
  their distances.
- **Devices**: a 16550 serial port; virtio-net on a tap, multi-queue,
  with checksum and segmentation offloads; virtio-blk on io_uring,
  multi-queue; virtio-vsock on Unix sockets; virtio-console;
  virtio-iommu or Intel VT-d.
- **Passthrough**: host PCI functions bound to vfio-pci, through VFIO and
  iommufd; devices served over vfio-user.
- **Control**: a REST API on a Unix socket, and `omega-remote` to use it.
  A VM is JSON that `--config` takes and `omega-remote info` prints.

## PCI Express

Where most VMMs give the guest one flat PCI bus, omega-vmm gives it a PCI
Express fabric:

- **Hierarchy**: root ports and switches, each port a native hot-plug
  slot that `omega-remote plug` and `unplug` fill and empty.
- **Errors**: Advanced Error Reporting in every port. A device server
  that dies is a surprise removal and a Surprise Down error, and
  `omega-remote inject-error` has a port detect any error it could.
- **SR-IOV**: ARI and ACS, with VFs the guest's own driver enables.
- **IOMMU**: virtio-iommu, or with `--iommu intel` a VT-d remapping
  unit, for the devices below each root port with `iommu=on`.
- **PCIe link**: a device in another process, or on another host,
  exchanging TLPs with its port over a Unix socket or TCP. It keeps its
  own configuration space, BARs and MSI-X table, as hardware does.
- **RTL devices**: SystemVerilog chips, run in Verilator and served on a
  PCIe link or over vfio-user, which Linux drives with its own drivers.

| Chip | |
| --- | --- |
| `nvme0` | NVMe 1.2 controller, 2 VFs |
| `virtio_net0` | virtio-net on a host tap |
| `virtio_blk0` | virtio-blk on on-chip RAM |
| `accel0` | SR-IOV accelerator, [out-of-tree driver](drivers/accel) |

## Build

```sh
sudo apt install $(cat apt-requirements.txt)    # and rustup, uv
make all
examples/boot.sh nvme0    # a guest with nvme0 behind root port rp0
```

`boot.sh` runs:

```sh
omega-nvme0 --pcie-link unix:/tmp/nvme0.sock &
omega-vmm --kernel build/vmlinuz --initramfs build/guest.cpio \
    --root-port id=rp0,iommu=on --pcie-link addr=unix:/tmp/nvme0.sock,bus=rp0
```

[`examples/`](examples) also has SR-IOV, hot-plug and a VM from JSON.

## Tests

```sh
make test                  # RTL, conformance and VMM; no VM
make e2e CHIP=nvme0        # boot Linux, test a chip through its driver
make vmm-e2e               # SR-IOV, hot-plug, AER, topology, the VMM's devices
sudo tools/vfio-bind.sh 0000:01:00.0
make vfio-e2e DEVICE=0000:01:00.0  # a host GPU through NVIDIA's driver
```

## Layout

| | |
| --- | --- |
| [`vmm/`](vmm) | `omega-vmm` and `omega-remote` |
| [`crates/`](crates) | PCI, virtio and NVMe specs; the PCIe link; interrupts; VFIO |
| [`chips/`](chips) | RTL devices: registers, SystemVerilog, tests |
| [`ip/`](ip) | RTL shared by chips: PCIe endpoint, virtio transport |
| [`sim/`](sim) | Verilator, and the root complex a chip is tested in |
| [`servers/`](servers) | a chip, served on a PCIe link or over vfio-user |
| [`e2e/`](e2e) | the guest's tests and their runner |

[MIT](LICENSE). [Contributing](CONTRIBUTING.md).
