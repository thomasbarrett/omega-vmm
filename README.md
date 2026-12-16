# omega-vmm

[![CI](https://github.com/thomasbarrett/omega-vmm/actions/workflows/ci.yml/badge.svg)](https://github.com/thomasbarrett/omega-vmm/actions/workflows/ci.yml)

A virtual machine monitor for Linux guests on KVM, in Rust, built on
[rust-vmm](https://github.com/rust-vmm) crates, that gives its guests a PCI
Express fabric; and a place to build the devices on it, in SystemVerilog or
Rust, which Linux drives with its own drivers. x86-64.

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
  own configuration space, BARs and MSI-X table, as hardware does. The
  chips of [Building devices](#building-devices) are served this way, or
  over vfio-user.

## Building devices

A device is a chip on the fabric: a model of the PCIe hard IP, a shell,
and the chip's own logic, its core.

```
guest driver ── root port ── PCIe link ── hard IP   Rust, AMD PG213's user interface
                                          shell     AXI bridge, in Rust or RTL
                                          core      RTL, or a Rust Device
```

- **Cores** have only AXI ports, as an AWS F2 custom logic does: BAR0 on
  AXI4-Lite, BAR2 and DMA on 512-bit AXI4 with IDs, and MSI-X. A core
  declares the groups of [`pcie_core.svh`](ip/axi/rtl/pcie_core.svh) it
  uses; the shell ties off the rest.
- **The shell** bridges them to the hard IP with many requests in flight
  each way, sized by Device Control. The one in Rust is the default;
  `pcie_axi_bridge`, in RTL, passes the same tests and synthesizes. A
  design with a datapath of its own writes its own shell on the hard IP's
  streams, in either language.
- **Rust devices** implement `Device` at the same AXI-level boundary,
  without Verilator.

| AWS F2 | Core |
| --- | --- |
| OCL, AXI4-Lite | `s_axil_*`: BAR0 |
| PCIS, 512-bit AXI4 | `s_axi_*`: BAR2 |
| PCIM, 512-bit AXI4 | `m_axi_*`: DMA |
| `apppf_irq` | `irq_*`: MSI-X |

| Chip | |
| --- | --- |
| `nvme0` | NVMe 1.2 controller, 2 VFs, ATS, a 2 MiB CMB |
| `virtio_net0` | virtio-net on a host tap |
| `virtio_blk0` | virtio-blk on on-chip RAM |
| `accel0` | SR-IOV accelerator, [out-of-tree driver](drivers/accel) |
| `dpu0` | DPU: virtio-net functions for the host; on a second link, to the DPU's own OS (Ubuntu), the eSwitch manager, [whose driver](drivers/dpu) represents each vport and offloads tc flower rules, and so Open vSwitch's flows, to its flow table |

### Designing a chip

A chip is a directory, in [`chips/`](chips) or a repository of its own:

| | |
| --- | --- |
| `chip.toml` | What it presents on PCI Express: IDs, BARs, MSI-X, SR-IOV, ATS |
| `regs.rdl` | Its registers, in SystemRDL |
| `<link>.rdl` | Those of another link, a `[link.<link>]` of `chip.toml`, to a guest of its own |
| `rtl/` | Its logic; the top module is named after the chip |
| `tests/` | Its tests, in Rust, on a simulated root complex |

Its register block and Rust constants are generated, and its RTL
Verilated, as it builds; `chip.toml` and the ports its RTL declares are
checked against each other. `cargo chip new` writes the rest: a
`Cargo.toml` and a line each of `build.rs` and `src/`.

```sh
cargo chip new chips/mynic    # or ../mynic, out of this checkout
cargo test -p mynic           # its tests, and those every chip passes
cargo chip run mynic          # boot a guest with it on root port rp0
cargo chip e2e nvme0          # boot a guest and run chip.toml's check
cargo chip synth mynic        # gates; also lint (Verilator -Wall) and docs
cargo chip check mynic        # lint, synth, clippy, tests and e2e
```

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

Ubuntu's cloud image, its root file system on a disk:
`make ubuntu` fetches it and runs [`examples/ubuntu.sh`](examples/ubuntu.sh).

A chip on a PCIe link. `cargo chip run nvme0` puts nvme0 behind root port
rp0, and runs:

```sh
nvme0 --pcie-link unix:/tmp/nvme0.sock &
omega-vmm --kernel build/vmlinuz --initramfs build/guest.cpio --iommu intel \
    --root-port id=rp0,iommu=on --pcie-link addr=unix:/tmp/nvme0.sock,bus=rp0
```

Ctrl-A x quits. [`examples/`](examples) also has SR-IOV, hot-plug and a VM
from JSON.

## Tests

```sh
make test                  # RTL, both shells, conformance and VMM; no VM
cargo chip e2e nvme0       # boot Linux, test a chip through its driver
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
| [`chips/`](chips) | The chips: manifest, registers, SystemVerilog, tests |
| [`ip/`](ip) | Shared by chips: AXI blocks and the core's ports, the RTL shell, virtio transport, RAM |
| [`sim/`](sim) | The hard IP, Rust shell and root complex a chip is tested in; Verilator bindings; a chip's build |
| [`servers/`](servers) | a chip, served on a PCIe link or over vfio-user |
| [`e2e/`](e2e) | the guest's tests and their runner |
| [`tools/`](tools) | `cargo chip`, and the scripts the Makefile runs |

[MIT](LICENSE). [Contributing](CONTRIBUTING.md).
