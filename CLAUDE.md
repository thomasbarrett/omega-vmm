# CLAUDE.md

Layout: [README.md](README.md#layout); pull requests and commits:
[CONTRIBUTING.md](CONTRIBUTING.md). Design notes live in
each component's header comment.

- `make test` runs the RTL and simulator tests in seconds, no VM (`cargo test`
  once `make fetch-cad venv` has set up the pinned Verilator and FuseSoC).
  `cargo chip e2e <chip>` boots a guest and needs `/dev/kvm`.
  `cargo chip check <chip>` runs everything for one chip.
- A chip's register block, `regs` module and port wiring are generated as
  it builds, from `chip.toml`, `regs.rdl` and its top module's ports;
  nothing generated is committed.
- A register change spans `regs.rdl`, the chip's RTL, its `tests/`, its
  guest check in `e2e/guest/src/` and any driver in `drivers/` that it uses.
