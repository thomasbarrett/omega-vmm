# Contributing

`make` lists targets. Run `make check` before sending a pull request; CI runs
it for every chip.

A chip's registers and PCI identity live in its `<chip>.rdl`. After changing
it, run `make regs` and commit the generated files with it.

## Terms

- **Chip**: one design, with its own PCI Device ID.
- **Revision**: a respin of a chip, told apart by its PCI Revision ID
  (`pci_revision`), not by a directory.
- **SKU**: one chip configured differently, told apart by its Subsystem ID.

## Layout

A component's root holds its manifests: the FuseSoC `.core`, SystemRDL
`.rdl`, Verilator `.vlt` waivers, and `Cargo.toml` if it has Rust. Sources
go in `rtl/` (design), `tb/` (SystemVerilog testbench), `src/` and `tests/`
(Rust, and a chip's guest test `e2e.sh`). Generated files are `rtl/gen/`,
`drivers/*/gen/` and `src/regs.rs`.

Code starts in the chip that uses it and moves out when a second chip
needs it: RTL to `ip/`, with the Rust that tests it; drivers to `drivers/`.

```
ip/                       RTL shared by chips, cores pcie:ip:<name>
  pcie_ep/                PCIe endpoint: transaction layer, config space, BAR0;
                          its crate exports endpoint_conformance!
  spram/                  single-port RAM that synthesis keeps as a macro
  virtio_pci/             virtio PCI transport; its crate is a test driver and
                          exports virtio_conformance!
chips/<chip>/             core pcie:chip:<chip>; crate of its model and vfio-user server
  kernel-modules          what the guest loads: from drivers/, else in-tree
crates/
  bridge/                 root complex, vfio-user server, test harness
  verilate/               build.rs helper: FuseSoC core → Verilated model as a Rust type
  verilate-tests/         its tests
drivers/<module>/         out-of-tree Linux kernel modules
guest/                    guest init, and e2e.sh: helpers for the chips' tests
tools/                    boot, downloads, initramfs, rdlgen, synthesis, release
```

## Adding a chip

1. Create `chips/<chip>/` from an existing chip:
   - `<chip>.core`, named `pcie:chip:<chip>`, depending on `pcie:ip:pcie_ep`;
   - a top level with the standard TLP-stream ports that passes
     `<chip>_id_pkg::PCIE_CFG` to `pcie_ep` (or a wrapper of it such as
     `virtio_pci`), with the register block on its `app_*` port;
   - `<chip>.rdl`, with every `pci_*` property set;
   - `Cargo.toml`, whose `lib.rs` gives the model `pcie_bridge::impl_chip!`
     and whose tests run `pcie_ep::endpoint_conformance!`, then test the
     chip's own registers;
   - `kernel-modules` and `tests/e2e.sh`.
2. If it uses a module from `drivers/`, add its Device ID to that ID table.
3. Run `make CHIP=<chip> regs check`.
