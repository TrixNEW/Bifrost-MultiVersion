# Maintaining

## How it fits together

Bifrost owns the connection: RakNet, encryption, login verification, limits, transfers. For a player whose login names
protocol 419 it hands every packet to `translate` in `src/plugin.zig`, which answers with *pass* (send as it is),
*handled* (here is what to send instead, possibly nothing) or *fail* (end the session). One session is only ever on one
worker, so its state needs no locks.

| file | what it is |
|---|---|
| `src/plugin.zig` | The plugin itself: registration, settings, counters |
| `src/translate.zig` | Rules: one entry per packet and direction, and the code that applies them |
| `src/wire.zig`, `src/nbt.zig`, `src/json.zig` | Bounds-checked reading and writing, without allocating |
| `src/v419/rules.zig` | The two tables for 1.16.100. Start here |
| `src/v419/clientbound.zig`, `serverbound.zig` | The translations the tables point to |
| `src/v419/join.zig`, `chunk.zig`, `entity.zig`, `inventory.zig`, `item.zig`, `skin.zig`, `forms.zig`, `commands.zig` | Translations big enough for their own file |
| `src/v419/palette.zig` | Block numbers of a server with hashed IDs or blocks of its own |
| `src/v419/tables.zig`, `data/` | Block, item and biome tables, generated |
| `src/packets.zig`, `src/v419/sounds.zig` | Generated lists |
| `vendor/bifrost` | Bifrost's plugin interface, copied from the revision in PROGRESS.md |

Rules to keep:

- Everything from the client is hostile. Use `Reader`, check counts with `count(minimum size)`, and return
  `error.Malformed` rather than guess.
- A failed split closes the session so Bifrost discards the pending batch. A required world setup packet also closes the session on failure.
- Nothing allocates after a session opened.
- A stand-in is for the client's eyes only. Going back, a number that names no backend block or item is refused.
- Where a translation is meant to differ from go-multiversion, say why in the rule's `deviates`.

## When Bifrost moves to a new Minecraft version

1. Move `tools/oracle/setup.sh` to revisions of go-multiversion and gophertunnel that speak it. Fetch them with
   `setup.sh`, then from `tools/oracle`:

   ```sh
   go run ./names ../../src/packets.zig            # every native packet
   go run ./tables ../../src/v419/data             # blocks and items
   go run ./fix ../../fixtures 8                   # inputs and expected outputs
   python3 sounds/gen.py ref/go-multiversion/protocols/v1_16_100/sound_events.go ../../src/v419/sounds.zig
   ```

   Run on the pinned revisions these give the files in this repository, apart from the order of a list in StartGame.
2. `zig build matrix` and `zig build test` fail for each new packet without a rule. Add one: `R.same`, `R.drop` with a
   reason, or a translation.
3. `zig build test` lists each packet that no longer matches. `-Donly=<number>` prints the bytes.
4. Copy `src/plugin/abi.zig` and `sdk.zig` of the new Bifrost to `vendor/bifrost` and run `integration/run.sh`.
5. Go through [validation.md](validation.md).

A packet with no rule is never forwarded at runtime. It is dropped and counted as unknown.

## Adding an older version

Give it a folder beside `v419` with its own `Session`, rules and tables, a number in `src/config.zig`, and a second
`registerProtocol` in `src/plugin.zig`. Nothing in `v419` is shared with it except what is in `src/`.
