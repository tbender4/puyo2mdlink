# Sega C2 arcade: two boards over CN2

Two real Sega C2 boards running *Puyo Puyo 2* 4-player link with **no link daughterboard.**
Instead, this patch makes the game talk to the other board through the CN2 connector.
The proposed cable uses five wires.

> **Hardware unverified.** The patch works in emulation. Hold off on burning the link
> EPROMs or connecting boards until the pinout, polarity, levels and timing are checked.

## Chips

The build targets two 27C040 program EPROMs per board, EPR-17241 (socket IC32) and EPR-17240
(IC31). MAME names them `epr-17241.ic32`
and `epr-17240.ic31`. Only the Japanese program ROMs are supported for now.

![C2 board with the patched EPROMs in IC32 and IC31, the originals below it](../screenshots/c2_board.jpg)

### Building

Put `puyopuy2.zip` (the MAME set) next to `build_c2.py` and run:

```sh
python3 build_c2.py
```

The output is `out/c2/epr-17241.ic32` and `out/c2/epr-17240.ic31`, plus
`out/c2/puyopuy2.zip`, the MAME set with those two chips in it (for MAME and BizHawk). Use
`--arcade PATH` for a zip elsewhere.

After editing `src/c2link.s` or `src/wire.s`, run `python3 build_c2.py --assemble`
before building. Changes to `src/wire.s` also need `python3 build.py --assemble`
for the Mega Drive. Both commands use GNU m68k binutils.

`python3 build_c2.py --bps` also writes `out/puyo2c2link.zip` as a redistributable patch release
(`epr-17241.ic32.bps`, `epr-17240.ic31.bps`). Apply each to the matching file extracted from
`puyopuy2.zip` with any BPS patcher (for example RomPatcher.js).

## Play in BizHawk

The Mega Drive launcher runs the C2 build on BizHawk's MAME core:

```
.\bizhawk\link2.ps1 -C2 [-Pads] [-EmuHawk path\to\EmuHawk.exe]
```

- Starts two EmuHawk windows, one per board: A has players 1 and 2, B players 3 and 4
- `-Pads` binds the same keyboard clusters and pads as on the Mega Drive build (see the
  README's *Play in BizHawk*): A and B are buttons 1 and 2, C inserts a coin, Start starts
- B keeps its saves in `SaveRAM_B`: the arcade save file is named after the game, so the two
  windows would otherwise write the same file
- Like the Mega Drive bridge, it moves whole bytes between the two windows instead of
  emulating the CN2 wire.

## Play in MAME (alternative)

```
.\mame\link2.ps1 -C2 [-Mame path\to\mame.exe]
```

- Starts two `puyopuy2` windows on `out/c2/puyopuy2.zip` with the `c2link` plugin
  (`mame/c2link`), as if their CN2 headers were cabled. Each board keeps its own NVRAM
  for the session
- The plugin plays the other board's side of the CN2 wire bit by bit, so this is the one
  that tests the wire
- MAME warns about the patched chips' checksums: press a key in each window to start

## Real hardware

### Cable

On the photographed 171-5992A, CN2 is the 12-pin right-angle header beside JAMMA.
Pin 1 is at the end away from JAMMA. The eight visible signal traces run to the FLT
row. Pitch looks close to 2.5 mm. Check pitch and housing fit on your board.
The [close-up of IC2 and IC3](../screenshots/c2_drivers.png) shows the A1603C markings.

![CN2 on a 171-5992A board, front left, rear copper (mirrored) right](../screenshots/c2_cn2.png)

Candidate parts ([JST NH dimensions](https://www.jst.co.uk/downloads/series/eNH_1.pdf#page=2))

- 2 x JST H12P-SHF-AA housings
- SHF-001T-0.8BS crimp contacts (AWG 28 to 22, insulation 1.2 to 1.7 mm)
- Stranded 24 AWG UL1007 wire

Proposed connections only. Cable resistors and power sequencing are still open.
Never hot-plug CN2 or assume it is safe to leave one board powered off.

| Board A | Board B |
|---|---|
| pin 1 (GND) | pin 1 (GND) |
| pin 10 (data out) | pin 2 (data in) |
| pin 11 (strobe out) | pin 3 (strobe in) |
| pin 2 (data in) | pin 10 (data out) |
| pin 3 (strobe in) | pin 11 (strobe out) |

### Expected link behaviour in emulation

- The game's TEST MODE communication check shows NG until the two boards are linked, then OK
- The link comes up about 5 seconds after power-on (the boards wait so that a board still
  linked from before can time out). **Coin up after that**, or the game starts a local game
- After about 4 seconds without progress the driver drops the link. Both sides can
  elect again once communication resumes.

## Test

```
python tests/test_wire.py --c2   # two simulated C2 boards on one cable
```

The wire test covers a disconnect before the last bit and between the strobe
and data reads. It assumes ideal pull-ups and the configured output polarity.
`tests/test_build.py` also checks the C2 build.
