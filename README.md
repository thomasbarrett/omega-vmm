# pcie-sim

[![CI](https://github.com/thomasbarrett/pcie-sim/actions/workflows/ci.yml/badge.svg)](https://github.com/thomasbarrett/pcie-sim/actions/workflows/ci.yml)

Boot a Linux guest with a SystemVerilog PCIe device attached, and test the
kernel driver against the RTL.

## Quick start

On Ubuntu 24.04, x86_64, with KVM:

```sh
sudo apt install $(cat apt-requirements.txt)
curl --proto '=https' -sSf https://sh.rustup.rs | sh
curl -LsSf https://astral.sh/uv/install.sh | sh
sudo usermod -aG kvm $USER    # then log in again

tools/boot accel0 --e2e
```

The first run downloads the Verilator, kernel and cloud-hypervisor that
[`versions.env`](versions.env) pins, builds the chip and its driver, boots a
guest, and runs [`chips/accel0/tests/e2e.sh`](chips/accel0/tests/e2e.sh) in
it. Drop `--e2e` for a shell in the guest.

## How it works

The chip is simulated with Verilator and served to
[cloud-hypervisor](https://github.com/cloud-hypervisor/cloud-hypervisor) over
vfio-user. Every config and MMIO access the guest makes reaches the chip as a
TLP, and the chip's own requests reach guest memory and raise interrupts.

```
 guest Linux       driver (accel.ko), lspci
      │ config + MMIO accesses
 cloud-hypervisor  --user-device
      │ vfio-user socket
 crates/bridge     vfio-user server → root complex → TLPs   (Rust)
      │ 32-bit TLP stream (valid/ready, sop/eop)
 chips/*           Verilated chip: pcie_ep IP + register block + logic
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
tools/boot virtio_net0 --tap pcie-tap0    # in one terminal
tools/boot virtio_net0 --tap pcie-tap1    # in another
```

## Usage

```sh
tools/boot accel0 --exec 'cat /sys/bus/pci/drivers/accel/*/version'
tools/boot accel0 --module path/to/accel.ko   # your build of the driver
tools/boot nvme0 --trace                      # record a waveform...
make CHIP=nvme0 wave                          # ...and open it
RUST_LOG=debug tools/boot accel0              # log every TLP to the device log
make test                                     # RTL and bridge tests, no VM
```

`tools/boot --help` and `make` list the rest.

### Without building

Each [release](https://github.com/thomasbarrett/pcie-sim/releases) has
`vfio-user-<chip>-x86_64-linux`: the chip's model in a static executable that
serves the device to any vfio-user client.

```sh
curl -fLo vfio-user-accel0 https://github.com/thomasbarrett/pcie-sim/releases/latest/download/vfio-user-accel0-x86_64-linux
chmod +x vfio-user-accel0
./vfio-user-accel0 --socket /tmp/accel0.sock &
cloud-hypervisor ... --memory size=512M,shared=on --user-device socket=/tmp/accel0.sock
```

`gh attestation verify vfio-user-accel0-x86_64-linux -R thomasbarrett/pcie`
checks that this repo's CI built it.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) covers the layout, the checks a pull
request must pass, and adding a chip.

## License

[MIT](LICENSE). The kernel driver is dual-licensed GPL-2.0 OR MIT, so it can
use the kernel's GPL-only symbols.
