# Link cable (untested on real hardware)

Joins two Model 1 Mega Drives by their rear EXT ports. Later models have no EXT port.

## Parts
- 2 x DE-9 **male** plugs (the EXT port is a female socket)
- 6 x 330 ohm resistors (current limit if both sides ever drive a line at once)
- 6-core cable, about 2 m at most

## Wiring

Pin numbers are the ones moulded on the plugs. Wire by number, not by position: a plug
seen from its back (solder side) is the mirror image of its front.

| Pin A | Signal | | Pin B | Signal |
|---|---|---|---|---|
| 1 | D0 | 330 ohm | 1 | D0 |
| 2 | D1 | 330 ohm | 2 | D1 |
| 3 | D2 | 330 ohm | 3 | D2 |
| 4 | D3 | 330 ohm | 4 | D3 |
| 7 | TH | 330 ohm | 9 | TR |
| 9 | TR | 330 ohm | 7 | TH |
| 8 | GND | direct | 8 | GND |
| 5 | +5V | **not connected** | 5 | |
| 6 | TL | not connected | 6 | |

D0-D3 go straight through; TH and TR cross. Never join the two +5V pins.

## Check before plugging in
The EXT port is the third I/O port (`$A10007`) and is taken to share the controller ports'
pinout (1-4 D0-D3, 5 +5V, 6 TL, 7 TH, 8 GND, 9 TR). That is not yet confirmed on a real console, so
measure on each console first, power on, nothing plugged in:
- pin 8 to the console's ground: 0 ohm (power off)
- pin 5 to pin 8: +5 V
- pins 1-4, 7 and 9 to pin 8: about +5 V (inputs idle high)

Then check the cable end to end for shorts between neighbouring pins.

## Use
Plug in with both consoles off. The first console to boot becomes the master (players 1/2),
the other one the slave (players 3/4). Pulling the cable mid-game shows LINK LOST.
