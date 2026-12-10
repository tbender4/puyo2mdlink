# Link cable

Two Model 1 Mega Drives are joined by a cable between their rear EXT ports. The port is found on
all Japanese Mega Drives and on US Genesis Model 1 boards up to V6.0; V6.5 and later boards lack it.

The EXT port is a DB-9 connector with very little clearance around its flange. Even so, the pins
of a modular DB-9 to RJ45 adapter fit, and two such adapters make the cable.

## Wiring

Every pin connects straight through except TH and TR, which cross over.

| Console A | | Console B |
|---|---|---|
| D0-D3 | 330 ohm each | D0-D3 |
| TH | 330 ohm | TR |
| TR | 330 ohm | TH |
| GND | direct | GND |

Leave +5V and TL unconnected; never join the two +5V pins. The EXT port lacks the 330 ohm
resistors the controller ports have, so the cable adds one to each signal line to protect the
consoles.

## Build: two DB-9 to RJ45 adapters

An example of the modular adapter:

![DB-9 to RJ45 adapter](../screenshots/db9_rj45_adapter.jpg)

### Parts
- 2 x [DB-9 male to RJ45 adapters](https://www.microcenter.com/product/216014/qvs-db-9-male-to-rj-45-female-serial-terminal-modular-adapter-white)
- 6 x [330 ohm resistors](https://www.digikey.com/en/products/detail/yageo/CFR-25JB-52-330R/1636)
- An Ethernet cable

The adapter linked above colours its wires by RJ45 pin as follows:

| RJ45 pin | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 |
|---|---|---|---|---|---|---|---|---|
| Wire | Blue | Orange | Black | Red | Green | Yellow | Brown | White |

In one adapter, cut every wire except Yellow and White and solder a 330 ohm resistor in series.
Leave the other adapter unmodified.

Insert each wire by the pin number on the EXT connector:

| Pin | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 |
|---|---|---|---|---|---|---|---|---|---|
| Signal | +5V | D3 | D2 | D1 | D0 | TR | GND | TH | TL |
| Adapter A | empty | Green | Red | Orange | **Blue** | **Brown** | Yellow | Black | empty |
| Adapter B | empty | Green | Red | Orange | **Blue** | **Black** | Yellow | Brown | empty |

The same, looking at the console's EXT port (5-hole row on top):

```
Adapter A
 top row:     5 Blue   4 Orange   3 Red     2 Green   1 (empty)
              D0       D1         D2        D3        +5V
 bottom row:      9 (empty)  8 Black   7 Yellow   6 Brown
                  TL         TH        GND        TR

Adapter B
 top row:     5 Blue   4 Orange   3 Red     2 Green   1 (empty)
              D0       D1         D2        D3        +5V
 bottom row:      9 (empty)  8 Brown   7 Yellow   6 Black
                  TL         TH        GND        TR
```

Apart from the resistors, the two adapters differ only in Black and Brown, which swap TH and TR.
That swap is the cable's crossover.

## Use
Plug in with both consoles off. The first console to boot becomes the master (players 1 and 2).

## Source
- [Plutiedev, I/O port pinout](https://plutiedev.com/io-pinout#ext-port)