# CLAUDE.md

Layout: [README.md](README.md#layout); pull requests and commits:
[CONTRIBUTING.md](CONTRIBUTING.md). Design notes live in
each component's header comment.

- `make test` runs the RTL and simulator tests in seconds, no VM (`cargo test`
  once `make fetch-cad venv` has set up the pinned Verilator and FuseSoC).
  `make e2e` boots a guest and needs `/dev/kvm`. `make check` runs
  everything for one chip (`CHIP=`, default accel0).
- `gen/` directories and `src/regs.rs` are generated from `<chip>.rdl`:
  edit the RDL, run `make regs`, commit both.
- A register change spans the RDL, the chip's RTL, its `tests/`, its guest
  check in `e2e/guest/src/` and any driver in `drivers/` that it uses.
