# Puyo Puyo 2 Mega Drive 4P Link

Four-player link play for *Puyo Puyo 2* (ぷよぷよ通, Compile 1994) on the **Mega Drive**: two
Model 1 consoles joined by a cable on their rear EXT ports, up to two players on each. The
arcade version (Sega C2) had this mode through a link board. Compile left it out of the Mega
Drive port, but much of the code and RAM layout survived; this project puts the mode back and
runs the arcade's own link code next to the Mega Drive game.

![4-player match: console A left, console B right](screenshots/match_4p.png)

*Console A (players 1 and 2) on the left, console B (players 3 and 4) on the right. Each
console plays its own two fields; the centre panel shows the other console's players as the
arcade's 3P / 4P mini fields.*

> **Status:** works in BizHawk and MAME (two linked instances). Not yet tried on real consoles.
> Feedback welcome, especially from anyone with two Model 1 consoles.

## What it does

- **2, 3 or 4 players** over two consoles. Each console detects its plugged-in pads, and the
  menu sign reads 2P, 3P or 4P LINK from both counts. Absent players' fields stay empty, as on
  the arcade.
- **LINK toggle on the mode menu**: on the 2P (ふたりでぷよぷよ) Carbuncle, Up / Down turns LINK
  on. A sign over Carbuncle shows LINK, WAITING (for the other console), then READY!. A on
  either console starts once both are ready. With LINK off, 2P VS is the normal local game.
- **Arcade link layer**: garbage, offsets, top-outs, round results and wins travel between the
  consoles with the arcade's own packet code, copied from your arcade ROM at build time.
- **Shared rule select**: one cursor, steered from both consoles, like the arcade's. The
  first console to power on (the master) also supplies the match options (margin time,
  offset, chain limit, wins or points) for linked matches; each console's saved options
  stay its own.
- **Join-in**: start a linked game while the other console is in a 1P game, and that game
  is interrupted with the Mega Drive's own challenger banner (乱入されたよ), as the arcade's
  link join-in does.
- **Pause**: Start pauses both consoles; Start on either resumes both. The game turns pausing off
  on a console once one of its players is knocked out, so pausing ends with the round's first
  knockout.
- **Arcade scoring**: each round ranks the players (10, 6, 3, 0 points) on the arcade's ranking
  screen; the 2P BATTLE COUNT option sets the number of rounds and the points decide the match.
- **Rematch or game over**: decided once (by the master) for both consoles.
- **LINK LOST**: a pulled cable, a reset console, or a console that never joined shows LINK
  LOST, then the console restarts.

## Screenshots

| Mode menu: LINK toggle | Both ready |
|---|---|
| ![LINK sign](screenshots/menu_sign.png) | ![READY](screenshots/menu_ready.png) |
| **Shared rule select** | **Level select** |
| ![Rule select](screenshots/rule_select.png) | ![Level select](screenshots/level_select.png) |
| **Players out, the rest play on** | **Pause on both consoles** |
| ![KO](screenshots/ko.png) | ![Pause](screenshots/pause.png) |
| **Join-in: B is in a 1P game** | **B gets the challenger banner** |
| ![Join-in request](screenshots/pull_request.png) | ![Join-in banner](screenshots/pull_banner.png) |
| **3 players (one pad on B)** | **Match result: points ranking** |
| ![3P match](screenshots/match_3p.png) | ![Result](screenshots/result.png) |

## Build

```
python build.py [--md "Puyo Puyo 2 (Japan) (v1.1).md"] [--arcade puyopuy2.zip] [-o out/puyo2_link.md]
```

- **Inputs:** your Mega Drive ROM and your arcade `puyopuy2.zip` (MAME set). The arcade link
  code is copied from the arcade ROM, and the sign and LINK LOST lettering use the Mega Drive
  game's own font, read from your ROM; no Sega code or graphics are stored here.
- **Tools:** Python 3 and GNU m68k binutils (`m68k-linux-gnu-as`, `ld`, `objcopy`, `nm`).
  Linux: `apt install binutils-m68k-linux-gnu`. Windows: the same inside WSL; without sudo,
  `apt-get download binutils-m68k-linux-gnu`, `dpkg -x` it into `~/m68k/root` and put wrappers
  in `~/m68k/bin` (build.py adds that folder to `PATH` in WSL).

## Play in BizHawk

`.\bizhawk\link2.ps1` starts two EmuHawk instances (Genesis core) running the Lua script
`bizhawk/md4plink.lua`. Side A is players 1 and 2, side B players 3 and 4. The script finds
`EmuHawk.exe` on `PATH`; otherwise pass `-EmuHawk path\to\EmuHawk.exe`.

BizHawk Lua cannot drive the EXT pins, so this link skips the wire: it completes each
console's election and moves the link bytes between the two consoles' buffers once per frame.
Side B runs with its own `config_B.ini` (copied from `config.ini` the first time), so on a
fresh BizHawk install start and close EmuHawk once before the first run.

Add `-Pads` once to bind four players (rewrites the Genesis binds in both configs and turns on
background input, so each window hears its players without focus):

| Player | Window | Keyboard (move, A B C, Start) | Pad |
|---|---|---|---|
| 1 | A | W A S D, Z X C, E | 1 |
| 2 | A | Y G H J, V B N, U | 2 |
| 3 | B | arrows, `,` `.` `/`, Enter | 3 |
| 4 | B | numpad 8 4 5 6, 1 2 3, numpad Enter | 4 |

Pad n is BizHawk's `Xn` (or `Jn` for a plain joystick): the nth controller in SDL's device
list, renumbered when one is plugged or unplugged, so plug all pads in before starting.
Background input means keys typed into other programs also reach the game.

## Play in MAME (alternative)

`.\mame\link2.ps1` starts two `megadrij` instances with the `md4plink` plugin
(`mame/md4plink`), which joins their EXT ports at the pin level, as the cable would. This is
the development and test path. The script finds `mame.exe` on `PATH`; otherwise pass
`-Mame path\to\mame.exe`.

## Real hardware

Untested so far. The cable is a DE-9 male to male lead between the two EXT ports with
D0-D3 straight, TH and TR crossed, and 330 ohm resistors; Model 1 consoles only.
Pin-by-pin wiring and the checks to make first: [docs/cable.md](docs/cable.md).

## Test

```
python tests/test_build.py   # copied arcade code: every outside reference relocated (needs capstone)
python tests/test_wire.py    # two consoles on one cable, instruction-interleaved (needs unicorn)
```

Technical notes: [docs/re_notes.md](docs/re_notes.md).

## Credits

- Arcade link protocol research and the MAME `transport.lua` journal:
  [puyo2link](https://github.com/tbender4/puyo2link) (CC0).
- Game research and tools reused from [puyopuy2e](https://github.com/tbender4/puyopuy2e)
  (Zanac's arcade translation, extended to Mega Drive and Saturn).
- *Puyo Puyo 2* © Compile 1994, Sega. No game data is distributed; the build reads your own
  ROMs.
