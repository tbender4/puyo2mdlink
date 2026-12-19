# Puyo Puyo 2 Mega Drive 4P Link

Four-player link play for *Puyo Puyo 2* (ぷよぷよ通, Compile 1994) on the **Mega Drive / Genesis**.
Two Model 1 consoles are joined by a cable on their rear EXT ports, with up to two players on
each.

The arcade version (Sega C2) had this mode through a link board. The Mega Drive port left it
out, but kept much of the code and RAM layout. This project transplants the mode back.

![4-player match: console A left, console B right](screenshots/match_4p.png)

**[Demonstration video here](https://www.youtube.com/watch?v=xRJfvGR6QDk)**

> The released Mega Drive build works on two [Model 1 consoles](#real-hardware)
> and in linked instances of BizHawk and MAME.

Download the latest BPS patch and helper scripts (`patch.sh` / `patch.ps1`) from
[Releases](https://github.com/tbender4/puyo2mdlink/releases). See [Patching](#patching) for the
ROMs it needs and how to apply it.

Have two Sega C2 arcade boards instead? See the
[Sega C2 arcade CN2 backport](docs/c2_notes.md).

## Features

This was developed with a console-friendly experience in mind.

### LINK toggle

- On the 2P Carbuncle (ふたりでぷよぷよ) in the mode menu, Up / Down toggles LINK mode
- Once the consoles are linked, the sign shows (up arrow) LINK: press Up to turn LINK mode on
- With LINK on, the sign shows WAITING until the other console turns LINK on too. When both consoles are in LINK mode, the sign shows READY!
- Once both are ready, A on either console starts the game
- With LINK off, 2P VS is the normal local game

| Press Up to turn it on | Waiting for the other console | Both ready |
|---|---|---|
| ![LINK](screenshots/sign_link.png) | ![WAITING](screenshots/sign_waiting.png) | ![READY](screenshots/sign_4p.png) |

### 2, 3 or 4 players over two consoles

- In the main menu, both consoles regularly poll to detect controllers
- The menu sign shows 2P, 3P or 4P LINK based on how many controllers are plugged in

| 2P: one pad on each | 3P: two pads on A, one on B | 4P: two pads on each |
|---|---|---|
| ![2P](screenshots/sign_2p_close.png) | ![3P](screenshots/sign_3p_close.png) | ![4P](screenshots/sign_4p_close.png) |

### Shared rule select

- The rule select screen shows the same cursor on both consoles
- Linked games use the options of the master console (the one that was powered on first)
- The other console's saved options are not overwritten

| Press Right: the cursor moves on both consoles |
|---|
| ![Rule select after a press of Right](screenshots/rule_sync_b.png) |

### Join-in

- It is possible to join another console in the middle of a 1P game.
- While the other console is in a 1P game, the sign shows JOIN!: press A, and that game gets
  the Mega Drive's challenger banner (乱入されたよ), like the arcade's join-in

| A shows JOIN!, B gets the challenger banner |
|---|
| ![Join-in banner](screenshots/pull_banner.png) |

### Pause

- Start pauses both consoles; Start on either one resumes both

### Match rules

- Linked games use the master console's GAME OPTION settings like local 2P VS. Choose between:
  - SENSYU (the default): 2P BATTLE COUNT 3 means first to 2 round for *any* player wins
  - POINT: each round ranks the players (10, 6, 3, 0 points); the most points wins
- Rematch or game over is decided once, by the master, for both consoles

### Connection Failures

- LINK LOST is shown when a cable is pulled, a console is reset, or the other console fails to join
- The console then restarts

### Communication Test

- OPTIONS > I/O TEST > COMMUNICATION TEST: port of the arcade TEST MODE's communication check
- LINK IS and LOOP IS show OK once the consoles are linked
- CONSOLE IS shows MASTER (players 1/2) or SLAVE (players 3/4), or ------ while unlinked

| Where it is | Two linked consoles |
|---|---|
| ![I/O TEST](screenshots/comm_menu.png) | ![COMMUNICATION TEST](screenshots/comm_linked.png) |

## In-Game Screenshots

![KO](screenshots/ko.png)

![Pause](screenshots/pause.png)

![Result](screenshots/result.png)

## Patching

Download `puyo2mdlink-vX.Y.bps` (X.Y: the version number), `patch.sh` and `patch.ps1`
from the [latest release](https://github.com/tbender4/puyo2mdlink/releases/latest).

Patching the game requires both the original Mega Drive and Arcade C2 ROM files. There is a
prerequisite of preparing an intermediate `base.bin` made from both ROMs. The structure is
the Mega Drive `Puyo Puyo 2 (Japan) (v1.1).md` appended with the binary data of `epr-17241.ic32` and
`epr-17240.ic31` from the arcade `puyopuy2` zip. The patch applies to `base.bin`, not to the Mega
Drive ROM directly, because the code the link needs is copied out of the original arcade ROMs.
The resulting file has a CRC32 of `6a05173b`.

For convenience, `patch.sh` (Linux, macOS) and `patch.ps1` (Windows) make `base.bin` and apply
the patch in one step (they are also in `tools/` in this repository). Put them, the patch and
both ROMs in one folder and run:

```sh
# Linux / macOS
sh patch.sh "Puyo Puyo 2 (Japan) (v1.1).md" puyopuy2.zip puyo2mdlink-vX.Y.bps
```

```powershell
# Windows PowerShell
powershell -ExecutionPolicy Bypass -File .\patch.ps1 "Puyo Puyo 2 (Japan) (v1.1).md" puyopuy2.zip puyo2mdlink-vX.Y.bps
```

The output is `Puyo Puyo 2 (Japan) (v1.1) [4P Link].md` next to the Mega Drive ROM file.

If you prefer another patching tool, you can still export `base.bin` with either script using the
switch `--base-only` (`-BaseOnly` in PowerShell). Then apply the `.bps` patch to it.

To make `base.bin` without the patch scripts:
```sh
# Linux / macOS:
unzip -j puyopuy2.zip epr-17241.ic32 epr-17240.ic31
cat "Puyo Puyo 2 (Japan) (v1.1).md" epr-17241.ic32 epr-17240.ic31 > base.bin
```

```powershell
# Windows (Command Prompt):
copy /b "Puyo Puyo 2 (Japan) (v1.1).md" + epr-17241.ic32 + epr-17240.ic31 base.bin
```

## Build From Source

Building requires both the original Mega Drive and Arcade C2 ROM files. A Python script is
provided to create the final patched game.

### Requirements
- Python 3

Put `Puyo Puyo 2 (Japan) (v1.1).md` and `puyopuy2.zip` (the MAME set) in this folder, next
to `build.py`, and run:

```sh
python3 build.py
```

The output is `out/puyo2_link.md`. To use ROMs elsewhere or another output name:
`python3 build.py --md PATH --arcade PATH -o OUT_ROM`.

### Generating the release patch
For releases, use `--bps` to write the patch described in [Patching](#patching) to
`out/puyo2mdlink.bps`.

### A note on the 68000 code
Normal builds use the included `src/link.bin` and `src/link_syms.json`.
After editing `src/link.s` or `src/wire.s`, run `python3 build.py --assemble`
before building the ROM. This requires `binutils-m68k-linux-gnu`.
Changes to `src/wire.s` also need a [C2 rebuild](docs/c2_notes.md#building).

## Play in BizHawk

A PowerShell script is provided to play this game over two instances of BizHawk:

```
.\bizhawk\link2.ps1 [-C2] [-Pads] [-EmuHawk path\to\EmuHawk.exe]
```

- Starts two EmuHawk windows (Genesis core) running `bizhawk/md4plink.lua`
  - Window A is players 1 and 2, window B is players 3 and 4
  - Finds `EmuHawk.exe` on `PATH`, or pass `-EmuHawk`
- `-C2` runs the Sega C2 build instead, on BizHawk's MAME core ([details](docs/c2_notes.md#play-in-bizhawk))
- Window B uses its own `config_B.ini`, copied from `config.ini` the first time
  - On a fresh BizHawk install, **start and close EmuHawk once before the first run**
- `-Pads` (run once) sets up four players in both configs, for both builds, and turns on
  background input, so each window reads its players without focus:

  | Player | Window | Keyboard (move, A B C, Start) | Pad |
  |---|---|---|---|
  | 1 | A | W A S D, Z X C, E | 1 |
  | 2 | A | Y G H J, V B N, U | 2 |
  | 3 | B | arrows, `,` `.` `/`, Enter | 3 |
  | 4 | B | numpad 8 4 5 6, 1 2 3, numpad Enter | 4 |

  - Pad n is BizHawk's `Xn` (or `Jn` for a plain joystick), in the order BizHawk finds the pads.
    Plugging or unplugging one renumbers the rest, so plug all pads in before starting.
  - With background input on, keys typed into other programs also reach the game
- BizHawk 2.11.1 may show an error about its `Lua` folder at start: click OK. It is a BizHawk
  bug when its Lua console restarts; the link script restarts and runs

## Play in MAME (alternative)

```
.\mame\link2.ps1 [-C2] [-Mame path\to\mame.exe]
```

- Starts two `megadrij` windows with the `md4plink` plugin (`mame/md4plink`)
- `-C2` runs the Sega C2 build instead ([details](docs/c2_notes.md#play-in-mame-alternative))
- Finds `mame.exe` on `PATH`, or pass `-Mame`

## Real hardware

The released Mega Drive build was tested on two Model 1 consoles with the
[EXT cable](docs/cable.md). The latest disconnect fix and the Sega C2 backport
have only been tested in emulation.

## Test

```
python tests/test_build.py   # copied arcade code relocated, link.bin up to date (needs capstone)
python tests/test_bps.py     # release patch round trip, no arcade bytes in it
python tests/test_wire.py    # two consoles on one cable, instruction-interleaved (needs unicorn)
python tests/test_wire.py --c2   # same checks on two simulated C2 boards
```

Technical notes:

- [docs/re_notes.md](docs/re_notes.md): Mega Drive vs arcade reverse engineering
- [docs/c2_notes.md](docs/c2_notes.md): Sega C2 build, chips and cable

## Credits

- Arcade link protocol research and the journal transport (`transport.lua`):
  [puyo2link](https://github.com/tbender4/puyo2link) (CC0)
- Game research and tools: [puyopuy2e](https://github.com/tbender4/puyopuy2e)
  (Zanac's arcade translation, extended to Mega Drive and Saturn)
- *Puyo Puyo 2* © Compile 1994, Sega. No game data is distributed; the build reads your own
  ROMs.
- License: MIT, see [LICENSE](LICENSE). It does not cover the game or the screenshots.
