# Performance

Measured on 4 CPUs of an Intel Xeon at 2.3 GHz, a shared virtual machine, ReleaseFast, 1 January 2027. Bifrost before is
revision cd565fb, after is 0a7360d. All players are simulated.

## Whole proxy

`integration/bench/run.sh ../bifrost <revision> versions+plugin`. Each player sends a 128 byte chat message 20 times a
second over encrypted RakNet, the server echoes it, and one worker does all the work. Times are there and back in microseconds,
with the load program on the same four CPUs. Each cell has both of two runs.

| players | setup | p50 | p95 | p99 | p99.9 | share of one core | allocations per message | resident MiB |
|---|---|---|---|---|---|---|---|---|
| 1 | before, native players | 519 / 471 | 746 / 708 | 1004 / 859 | 1049 / 897 | 0.8% / 0.7% | 0.00 | 17.8 / 17.9 |
| 1 | after, native players | 541 / 442 | 792 / 789 | 900 / 1097 | 979 / 1136 | 0.8% / 0.6% | 0.00 | 18.1 / 18.0 |
| 1 | after, native players, plugin loaded | 546 / 516 | 854 / 698 | 1004 / 1014 | 1040 / 1052 | 0.8% | 0.00 | 19.0 / 19.2 |
| 1 | after, 1.16.100 players | 678 / 472 | 846 / 658 | 1118 / 774 | 1140 / 897 | 1.0% / 0.6% | 0.00 | 19.3 |
| 1 | after, half and half | 662 / 689 | 919 / 973 | 1063 / 1113 | 1068 / 1309 | 1.0% | 0.00 | 19.3 / 19.2 |
| 50 | before, native players | 796 / 694 | 1338 / 1254 | 1582 / 1581 | 1865 / 1921 | 6.8% / 6.2% | 0.00 | 25.9 |
| 50 | after, native players | 868 / 780 | 1475 / 1352 | 1746 / 1632 | 2029 / 3186 | 7.3% / 6.7% | 0.00 | 26.1 / 26.0 |
| 50 | after, native players, plugin loaded | 879 / 731 | 1448 / 1269 | 1770 / 1538 | 2036 / 1788 | 7.3% / 6.4% | 0.00 | 27.3 |
| 50 | after, 1.16.100 players | 1497 / 1409 | 2308 / 2292 | 2649 / 2694 | 2967 / 3374 | 8.3% / 7.8% | 0.00 | 28.5 / 28.4 |
| 50 | after, half and half | 1284 / 950 | 2016 / 1707 | 2332 / 2029 | 2876 / 2446 | 8.2% / 7.2% | 0.00 | 28.1 / 28.2 |
| 150 | before, native players | 1285 / 1024 | 2659 / 2248 | 3489 / 2840 | 4658 / 3658 | 17.9% / 17.1% | 0.00 | 41.2 / 41.1 |
| 150 | after, native players | 1639 / 1248 | 3115 / 2537 | 3918 / 3180 | 4625 / 3969 | 18.8% / 17.8% | 0.00 | 41.3 |
| 150 | after, native players, plugin loaded | 1234 / 996 | 2396 / 1988 | 2909 / 2645 | 3638 / 4602 | 19.3% / 17.8% | 0.00 | 42.6 / 42.5 |
| 150 | after, 1.16.100 players | 1868 / 1927 | 3239 / 3621 | 4150 / 4500 | 5419 / 5541 | 21.7% / 19.7% | 0.00 | 46.5 / 46.3 |
| 150 | after, half and half | 1201 / 900 | 2259 / 1819 | 2766 / 2374 | 3327 / 2955 | 23.5% / 19.9% | 0.00 | 44.6 / 44.5 |
| 500 | before, native players | 1950 / 2112 | 5019 / 5286 | 6694 / 7154 | 8713 / 9284 | 52.8% / 53.5% | 0.00 | 92.7 / 93.1 |
| 500 | after, native players | 2045 / 1416 | 5048 / 3799 | 6501 / 5237 | 8549 / 7150 | 57.6% / 52.4% | 0.00 | 92.8 |
| 500 | after, native players, plugin loaded | 3796 / 1917 | 9282 / 4771 | 12958 / 6028 | 18231 / 7983 | 65.2% / 51.7% | 0.00 | 94.2 / 94.6 |
| 500 | after, 1.16.100 players | 5974 / 5563 | 11087 / 10159 | 13425 / 11891 | 15701 / 13162 | 62.9% / 63.1% | 0.00 | 107.8 / 108.0 |
| 500 | after, half and half | 2905 / 2995 | 7517 / 6986 | 9411 / 8547 | 11397 / 9982 | 63.4% / 63.7% | 0.00 | 101.9 |

What this says:

- A message allocates nothing, for either version.
- Native players cost the same before and after within what this machine can tell. Six more short runs with 500 players
  gave an average of 55.0% of a core before, 55.7% after, and 57.8% after with the plugin loaded, where single runs
  ranged from 49 to 63%. A cost of a few percent from having a plugin loaded can't be ruled out by these numbers.
- 500 players on 1.16.100 took about 63% of a core against 52 to 58% for native ones, and 28 KiB more memory each:
  12 KiB is the plugin's session, the rest the proxy's. Besides translating, their batches are always unpacked and
  packed again, and they use an older cipher that can't be encrypted in parallel.
  Their messages took 5.6 to 6.0 ms there and back against 1.4 to 3.8; that includes the load program doing the same
  cipher work on the same CPUs.

Not measured: real clients, real servers, chunk loading at scale, and any network but loopback.

## Translation alone

`zig build bench -Doptimize=ReleaseFast`, on recorded packets, and a mix resembling a fight. The translations are given
no allocator. The slowest one in a hundred is a chunk.

### clientbound, by packet

Zero bytes out is a packet sent on as it came, or not at all.

| packet | bytes in | bytes out | ns |
|---|---|---|---|
| MoveActorDelta | 24 | 15 | 16 |
| MoveActorAbsolute | 18 | 0 | 3 |
| SetActorData | 103 | 71 | 258 |
| LevelSoundEvent | 156 | 0 | 30 |
| Animate | 15 | 3 | 13 |
| ActorEvent | 14 | 4 | 13 |
| SetActorMotion | 15 | 14 | 11 |
| UpdateBlock | 12 | 12 | 28 |
| LevelEvent | 16 | 16 | 13 |
| UpdateAttributes | 258 | 57 | 29 |
| InventorySlot | 186 | 6 | 41 |
| NetworkStackLatency | 10 | 0 | 3 |
| SetScore | 40 | 27 | 55 |
| MobEquipment | 171 | 58 | 34 |
| Text | 190 | 180 | 27 |
| LevelChunk | 8446 | 8584 | 9776 |
| StartGame | 1153 | 24905 | 654 |
| AddPlayer | 432 | 273 | 349 |
| AddActor | 244 | 164 | 298 |
| InventoryContent | 367 | 28 | 45 |
| CraftingData | 4919 | 0 | 3 |
| PlayerList | 201 | 206 | 151 |
| AvailableCommands | 533 | 437 | 132 |
| ModalFormRequest | 17 | 17 | 20 |
| CreativeContent | 571 | 133 | 131 |
| CameraAimAssistPresets | 1529 | 0 | 4 |

### serverbound, by packet

Zero bytes out is a packet sent on as it came, or not at all.

| packet | bytes in | bytes out | ns |
|---|---|---|---|
| PlayerAuthInput | 54 | 99 | 33 |
| Animate | 5 | 10 | 14 |
| InventoryTransaction | 489 | 64 | 153 |
| PlayerAction | 11 | 17 | 27 |
| LevelSoundEvent | 35 | 57 | 31 |
| MobEquipment | 155 | 69 | 57 |
| Interact | 5 | 6 | 11 |
| CommandRequest | 91 | 96 | 17 |
| ItemStackRequest | 7 | 14 | 22 |

### Fight mix, by sessions

Percentiles include about 21 ns of reading the clock.

| direction | sessions | threads | packets/s | ns per packet | p50 | p95 | p99 | p99.9 |
|---|---|---|---|---|---|---|---|---|
| clientbound | 1 | 1 | 6131912 | 163 | 56 | 319 | 9640 | 9840 |
| clientbound | 50 | 1 | 6027509 | 166 | 57 | 325 | 9541 | 10131 |
| clientbound | 50 | 4 | 24414585 | 164 | 58 | 331 | 9597 | 9913 |
| clientbound | 150 | 1 | 6150240 | 163 | 55 | 314 | 9454 | 9841 |
| clientbound | 150 | 4 | 23715627 | 169 | 63 | 339 | 9496 | 10035 |
| clientbound | 500 | 1 | 5952829 | 168 | 57 | 327 | 9784 | 10150 |
| clientbound | 500 | 4 | 24037413 | 166 | 63 | 331 | 9471 | 9773 |
| serverbound | 1 | 1 | 20106636 | 50 | 67 | 114 | 307 | 466 |
| serverbound | 50 | 1 | 20469401 | 49 | 67 | 113 | 304 | 464 |
| serverbound | 50 | 4 | 71763915 | 56 | 75 | 209 | 342 | 526 |
| serverbound | 150 | 1 | 19827086 | 50 | 67 | 114 | 308 | 457 |
| serverbound | 150 | 4 | 77518451 | 52 | 71 | 179 | 322 | 493 |
| serverbound | 500 | 1 | 20063072 | 50 | 69 | 119 | 317 | 483 |
| serverbound | 500 | 4 | 80362763 | 50 | 67 | 119 | 307 | 470 |
