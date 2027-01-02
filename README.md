# MultiVersion for Bifrost

Lets Minecraft 1.16.100 (protocol 419) clients join a [Bifrost](https://github.com/TrixNEW/Bifrost) proxy beside
clients of the version Bifrost speaks (1.26.70, protocol 2259). The servers behind the proxy, and every other plugin,
only ever see native packets. Native players are not touched.

Written in Zig 0.17, for Linux. Nothing but the plugin file is needed at runtime.

**It has not been played with a real Minecraft client yet.** It was checked against recordings of
[go-multiversion](https://github.com/shawtymarco/go-multiversion) and with a simulated client in the real proxy. Go
through the [list of things to try](docs/validation.md) with a real 1.16.100 client before relying on it.

## Install

1. Build Bifrost at revision 1462d7a or a later revision that supports plugin API revision 11 and protocol 2259.
2. `zig build -Doptimize=ReleaseFast` here, and copy `zig-out/plugins/MultiVersion.so` into Bifrost's `plugins/`.
3. Give Bifrost a RakNet address, as 1.16.100 knows no other transport, and use managed sessions:

   ```toml
   [raknet]
   bind = "0.0.0.0:19132"
   ```

4. Optionally copy [MultiVersion.toml](MultiVersion.toml) into `plugins/` and change it.

Bifrost logs `Minecraft 1.16.100 (protocol 419) clients can join`. Logins are verified as Bifrost verifies all others:
1.16.100 players need a login signed by Mojang. The fields that current servers insist on in a login
and 1.16.100 does not send are added at their neutral value.

## Watching it

`/multiversion`, for operators, shows the sessions and how many packets went through unchanged, translated, dropped or
failed. What should stay at zero:

| counter | what it means |
|---|---|
| unknown | The backend speaks a newer protocol than this build knows |
| untranslatable | A packet from the backend could not be read or expressed |
| malformed | A client sent something unreadable, and was disconnected |
| registry mismatches | The backend numbers items or blocks unlike a stock server; see below |

The log names failed packets by number and direction. It never holds their contents.

## What 1.16.100 players do without

- Blocks and items added since 1.16.100 look like the nearest old one, or are air, or are not shown. The server still
  decides what they are: a stand-in never gives a client a say over the real thing.
- The world below y = 0 and above y = 255.
- The recipe book. 1.16.100 is known to crash on a current recipe list, so it keeps its own.
- Items a server added itself are hidden, and its blocks show as the `custom_block` of the settings.
- Jumping with a horse, which 1.16.100 reports in a way the native protocol has no packet for.
- Camera scripts, dialogue screens and everything else there was no packet for. [docs/matrix.json](docs/matrix.json)
  lists every packet in both directions, what happens to it and why.

It cannot work at all with a server that sends chunks section by section on request, or through the client's chunk
cache. A server whose item list differs from the stock one gets players who see no items. An ordinal block registry
with unknown custom block traits is rejected because those traits affect every following block ID.

Bulk block updates become individual block packets for 1.16.100. Bifrost revision `1462d7a` allows up to 2,048
translated packets per input batch. Exceeding that limit during a split update disconnects the affected player.

## Development

```sh
zig build test                     # unit, comparison, damaged input and lifecycle tests
integration/run.sh ../bifrost      # a simulated client in the real proxy
zig build bench -Doptimize=ReleaseFast
zig build matrix                   # rewrites docs/matrix.json
```

[docs/maintaining.md](docs/maintaining.md) explains how it is put together and what to do when Bifrost moves to a new
version. [docs/performance.md](docs/performance.md) has measurements.

Apache 2.0. Parts derived from MIT licensed projects are listed in [NOTICE](NOTICE).
