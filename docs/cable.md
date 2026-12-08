# Link cable

Joins two Model 1 Mega Drives by their rear EXT ports (all Japanese Mega Drives; US Genesis
Model 1 V6.5 and later lack the port).

## Parts
- 2 x DE-9 male plugs
- 6 x 330 ohm resistors
- 6-core cable, 2 m at most

## Wiring

| Signal A | | Signal B |
|---|---|---|
| D0-D3 | 330 ohm each | D0-D3 |
| TH | 330 ohm | TR |
| TR | 330 ohm | TH |
| GND | direct | GND |

Leave +5V and TL unconnected; never join the two +5V pins. The resistors protect a console
that is off while the other is on (the EXT port lacks the controller ports' 330 ohm on TH/TR).

## Pin numbers
Sources disagree, so measure one console first: GND has 0 ohm to the console's ground, +5V
reads 5 V with the console on.

| Signal | D0 | D1 | D2 | D3 | +5V | TL | TH | GND | TR |
|---|---|---|---|---|---|---|---|---|---|
| Controller-port numbering | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 |
| Mirrored numbering | 5 | 4 | 3 | 2 | 1 | 9 | 8 | 7 | 6 |

Wire by the numbers moulded on the plugs.

## Use
Plug in with both consoles off. The first console to boot is the master (players 1/2).

## First test: one console off
With the cable fitted and the other console **off**, power one console and leave its mode menu
cursor on 2P for 30 s. No LINK sign should appear (it needs the link up, `link_menu`,
`src/link.s:1082-1083`), and no coin chime should play (it plays at every link up). If either
shows, TR reads low (the off console holds it low, or it floats: repeat with the cable
unplugged to tell which), the election reads that as a peer, and `src/wire.s` needs a fix
(untested).

## Sources
- [Plutiedev, I/O port pinout](https://plutiedev.com/io-pinout): mirrored EXT numbering, no 330 ohm on EXT TH/TR
- [ConsoleMods, Genesis connector pinouts](https://consolemods.org/wiki/Genesis:Connector_Pinouts): controller-port numbering
