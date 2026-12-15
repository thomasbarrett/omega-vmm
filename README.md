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
- **Peer-to-peer**: TLPs route as in PCI Express: by address and ACS
  through switches, by Requester ID back, and through the Root Complex
  and its IOMMU. nvme0's Controller Memory Buffer is Linux's p2pmem.
- **IOMMU**: virtio-iommu, or with `--iommu intel` a VT-d remapping
  unit, for the devices below each root port with `iommu=on`. Under
  VT-d, a device on a PCIe link may use Address Translation Services.
- **PCIe link**: a device in another process, or on another host,
  exchanging TLPs with its port over a Unix socket or TCP. It keeps its
  own configuration space, BARs and MSI-X table, as hardware does.
- **RTL devices**: SystemVerilog chips, run in Verilator and served on a
  PCIe link or over vfio-user, which Linux drives with its own drivers.
  A chip's core has only AXI ports, as an AWS F2 custom logic does: BAR0
  on AXI4-Lite, BAR2 and DMA on 512-bit AXI4 with IDs, and MSI-X. A shell
  bridges them to the PCIe hard IP's AXI4-Stream interface (AMD PG213),
  with many requests in flight each way, sized by Device Control: in
  Rust, which also takes devices written in Rust, or `pcie_axi_bridge` in
  RTL.

| Chip | |
| --- | --- |
| `nvme0` | NVMe 1.2 controller, 2 VFs, ATS, a 2 MiB CMB |
| `virtio_net0` | virtio-net on a host tap |
| `virtio_blk0` | virtio-blk on on-chip RAM |
| `accel0` | SR-IOV accelerator, [out-of-tree driver](drivers/accel) |

## Build

```sh
sudo apt install $(cat apt-requirements.txt)    # and rustup, uv
make all
```

## Run

A kernel and an initramfs, the guest's whole root file system in memory:

```sh
omega-vmm --kernel build/vmlinuz --initramfs build/guest.cpio
```

Ubuntu's cloud image, its root file system on a disk. `make ubuntu` fetches
the image with its kernel and initrd, makes a cloud-init seed that sets the
password to `ubuntu`, and runs:

```sh
omega-vmm --kernel build/cloudimg/vmlinuz --initramfs build/cloudimg/initrd \
    --cpus 2 --memory 2G \
    --cmdline "console=ttyS0 root=LABEL=cloudimg-rootfs ro systemd.mask=systemd-networkd-wait-online.service" \
    --root-port id=rp0 --root-port id=rp1 \
    --disk path=disk.raw,bus=rp0 --disk path=seed.img,readonly=on,bus=rp1
```

Without a NIC, the mask keeps Ubuntu from waiting two minutes for a
network.

A chip on a PCIe link. `examples/boot.sh nvme0` puts nvme0 behind root port
rp0, and runs:

```sh
omega-nvme0 --pcie-link unix:/tmp/nvme0.sock &
omega-vmm --kernel build/vmlinuz --initramfs build/guest.cpio \
    --root-port id=rp0,iommu=on --pcie-link addr=unix:/tmp/nvme0.sock,bus=rp0
```

Ctrl-A x quits. [`examples/`](examples) also has SR-IOV, hot-plug and a VM
from JSON.

## Tests

```sh
make test                  # RTL, conformance and VMM; no VM
make e2e CHIP=nvme0        # boot Linux, test a chip through its driver
make vmm-e2e               # SR-IOV, hot-plug, AER, P2P, topology, the VMM's devices
make ubuntu-e2e            # Ubuntu's cloud image, checked by cloud-init
sudo tools/vfio-bind.sh 0000:01:00.0
make vfio-e2e DEVICE=0000:01:00.0  # a host GPU through NVIDIA's driver
```

## Layout

| | |
| --- | --- |
| [`vmm/`](vmm) | `omega-vmm` and `omega-remote` |
| [`crates/`](crates) | PCI, virtio and NVMe specs; the PCIe link; interrupts; VFIO |
| [`chips/`](chips) | RTL devices: registers, SystemVerilog, tests |
| [`ip/`](ip) | RTL shared by chips: AXI, the AXI bridge for PCIe, virtio transport |
| [`sim/`](sim) | Verilator; the PCIe hard IP, AXI shell and root complex a chip is tested in |
| [`servers/`](servers) | a chip, served on a PCIe link or over vfio-user |
| [`e2e/`](e2e) | the guest's tests and their runner |

[MIT](LICENSE). [Contributing](CONTRIBUTING.md).
