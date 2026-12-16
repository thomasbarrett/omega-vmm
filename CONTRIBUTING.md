# Contributing

1. For a new chip, IP block or VMM feature, open an issue first.
2. Keep one change to a pull request.
3. Run `cargo chip check <chip>` for each chip it touches, and
   `make vmm-e2e` if it touches `vmm/`.
4. Answer review by amending and force-pushing, so every commit passes.

To add a chip, run `cargo chip new chips/<chip>` and give it a Device ID in
its `chip.toml` (and in the ID table of any driver it uses).

## Commits

```
vmm: wait for a device server that is still starting

Scripts had to poll for the socket before starting omega-vmm.

Fixes #12
```

The subject is `<component>: <what changes>`, lower case, under 72
characters; the component is its directory. The body says why, wrapped at
72.
