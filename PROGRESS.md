# Progress

Working record for the 1.16.100 adapter. Newest state first; read this before resuming.

## Scope

Native protocol 2259 (1.26.70) and protocol 419 (1.16.100) only.

## Where things are

- Bedwire: branch `claude/project-thread-53bigg`, commit 0a0c41c (CFB8, fixed pack response, previous Mojang root).
- Bifrost: same branch name, commit e25e977 (protocol adapter interface, API revision 11).
- Reference: go-multiversion eec5cc8 with gophertunnel 6235b3f, driven by `tools/oracle`.

## Loop

1. `tools/oracle/fix` writes `fixtures/*.bin`: each input with what the reference produced.
2. `zig build test` lists every packet whose translation differs. `-Donly=<id>` prints the bytes.
3. A packet is done when it matches, or when `deviates` in its rule says why it must not.

## State

- [x] Every packet in both directions; all match the reference or say why not (docs/matrix.json)
- [x] Blocks, items, chunks; hashed block IDs; servers with their own blocks
- [x] Plugin entry, config, counters
- [x] Comparison, damaged input, lifecycle and proxy tests; benchmarks; guide
- [ ] A real 1.16.100 client (docs/validation.md)
