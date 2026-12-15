# omega-vmm

[![CI](https://github.com/thomasbarrett/omega-vmm/actions/workflows/ci.yml/badge.svg)](https://github.com/thomasbarrett/omega-vmm/actions/workflows/ci.yml)

A KVM virtual machine monitor for devices written in SystemVerilog.

The guest sees a PCI Express fabric: root ports, switches, hot-plug slots,
SR-IOV, ACS and an IOMMU. A device runs in its own process, attached to
a port by a TLP link over a Unix socket or TCP, or by vfio-user; or it is
a host PCI function the VMM opens through VFIO. A device is Rust,
Verilated RTL or hardware, and Linux drives each with its own unmodified
driver.

```sh
sudo apt install $(cat apt-requirements.txt)    # and rustup, uv
make all
examples/boot.sh nvme0
```

In short, `boot.sh` runs:

```sh
omega-nvme0 --tlp unix:/tmp/nvme0.sock &
omega-vmm --kernel build/vmlinuz --initramfs build/guest.cpio \
    --root-port id=rp0,iommu=on --tlp addr=unix:/tmp/nvme0.sock,bus=rp0
```

## Devices

| | |
| --- | --- |
| `nvme0` | NVMe 1.2 controller, 2 VFs |
| `virtio_net0` | virtio-net on a host tap |
| `virtio_blk0` | virtio-blk on on-chip RAM |
| `accel0` | SR-IOV accelerator, [out-of-tree driver](drivers/accel) |
| VMM | 16550 serial port, virtio-net, virtio-blk, virtio-vsock, virtio-iommu, virtio-console |
| host PCI function | bound to vfio-pci: `--vfio`, or `omega-vfio` on a link |

## Tests

```sh
make test                  # RTL, conformance and VMM; no VM
make e2e CHIP=nvme0        # boot Linux, test the device through its driver
make vmm-e2e               # SR-IOV, hot-plug, the VMM's devices
sudo tools/vfio-bind.sh 0000:01:00.0
make vfio-e2e DEVICE=0000:01:00.0  # a host GPU through NVIDIA's driver
```

## Layout

| | |
| --- | --- |
| [`chips/`](chips) | RTL devices: registers, SystemVerilog, tests |
| [`ip/`](ip) | RTL shared by chips: PCIe endpoint, virtio transport |
| [`sim/`](sim) | Verilator, and the root complex a chip is tested in |
| [`servers/`](servers) | a chip, or a host PCI function (`omega-vfio`), served on a link |
| [`vmm/`](vmm) | `omega-vmm` and `omega-remote` |
| [`crates/`](crates) | PCI, virtio and NVMe specs; the TLP link; interrupts; VFIO |
| [`e2e/`](e2e) | the guest's tests and their runner |
| [`examples/`](examples) | SR-IOV, hot-plug, a VM from JSON |

[MIT](LICENSE). [Contributing](CONTRIBUTING.md).
