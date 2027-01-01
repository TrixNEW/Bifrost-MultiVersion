# Progress

Working record for the 1.16.100 adapter. Newest state first; read this before resuming.

## Scope

Native protocol 2259 (1.26.70) and protocol 419 (1.16.100) only.

## Where things are

- Bedwire: branch `claude/project-thread-53bigg`, commit 0a0c41c (CFB8, fixed pack response, previous Mojang root).
- Bifrost: same branch name, commit 0a7360d (protocol adapter interface, API revision 11).
- Reference: go-multiversion eec5cc8 with gophertunnel 6235b3f, driven by `tools/oracle`.

## Loop

1. `tools/oracle/fix` writes `fixtures/*.bin`: each input with what the reference produced.
2. `zig build test` lists every packet whose translation differs. `-Donly=<id>` prints the bytes.
3. A packet is done when it matches, or when `deviates` in its rule says why it must not.

## State

- [x] Frame: wire cursors, rule tables, fixture comparison
- [ ] Clientbound packets
- [ ] Serverbound packets
- [ ] Blocks, items, chunks
- [ ] Plugin entry, config, counters
- [ ] Benchmarks, matrix, guide
