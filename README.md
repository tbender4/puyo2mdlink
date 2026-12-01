# puyo2mdlink

Four-player link play for **Puyo Puyo 2 (Mega Drive)**: two Model 1 consoles
joined by a cable on their rear EXT ports, two players on each. The arcade
version (Sega C2) had this mode through a link board; Compile cut it from the
Mega Drive port, but most of the code and RAM layout survived. This project
puts it back.

Work in progress.

## Build

```
python build.py [--md "Puyo Puyo 2 (Japan) (v1.1).md"] [--arcade puyopuy2.zip] [-o out/puyo2_link.md]
```

- Inputs: the Mega Drive ROM, and the arcade `puyopuy2.zip` (MAME set). The
  arcade packet layer is copied from it at build time; no Sega code is stored
  here. The English patch from [puyopuy2e](https://github.com/zanac/puyopuy2e)
  is a valid `--md` input too (link code sits at `0x120000`, past its data).
- Tools: GNU m68k binutils (`m68k-linux-gnu-as`, `ld`, `objcopy`, `nm`).
  Linux: `apt install binutils-m68k-linux-gnu`. Windows: the same inside WSL;
  without sudo, `apt-get download binutils-m68k-linux-gnu`, `dpkg -x` it into
  `~/m68k/root` and put wrappers in `~/m68k/bin` (build.py adds that folder
  to `PATH` in WSL).

## Test

```
python tests/test_build.py   # copied arcade code: every outside reference relocated (needs capstone)
python tests/test_wire.py    # two consoles on one cable, instruction-interleaved (needs unicorn)
```

## Play in MAME

`.\link2.ps1` starts two `megadrij` instances with the `md4plink` plugin
(`mame/md4plink`), which joins their EXT ports. Side A is the master console
(players 1/2), side B the slave (players 3/4).

## Cable (real hardware, untested)

DE-9 male to male, EXT port to EXT port, Model 1 consoles only (pin numbers,
parts and checks: [docs/cable.md](docs/cable.md)):

| Console A | | Console B |
|---|---|---|
| D0-D3 | 330 ohm each | D0-D3 |
| TH | 330 ohm | TR |
| TR | 330 ohm | TH |
| GND | direct | GND |

+5V and TL stay unconnected. The EXT port is female and mirrored relative to
the front ports, so a front-port link cable with gender changers does not fit.

## Credits

- Arcade link protocol and the `transport.lua` journal: [puyo2link](https://github.com/tbender4/puyo2link) (CC0).
