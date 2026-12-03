"""Bind 4 players across two EmuHawk configs: side A = players 1/2, side B = 3/4.

Binds both builds: the Mega Drive one (Genesis core) and the Sega C2 one (MAME core,
which has no default binds). On the C2 each window is one board with its players 1
and 2: A and B are buttons 1 and 2, C inserts a coin, Start is that player's start.

usage: python pads.py <BizHawk folder>   (writes config.ini and config_B.ini there)

Each player gets one keyboard cluster and one pad. BizHawk 2.11 names pads by SDL
device index ("X3" = third device if it is a game controller, "J3" if a plain
joystick), so player n gets pad n of either kind. Background input is on for
keyboard and pads, since both windows must hear their players while only one has
focus. Keys avoid the default unmodified hotkeys (F I M P Q R Tab - = 0-9 F1-F12).
"""
import json
import shutil
import sys
from pathlib import Path

#          Up         Down       Left       Right      A          B          C          Start
KEYS = {1: ('W',       'S',       'A',       'D',       'Z',       'X',       'C',       'E'),
        2: ('Y',       'H',       'G',       'J',       'V',       'B',       'N',       'U'),
        3: ('Up',      'Down',    'Left',    'Right',   'Comma',   'Period',  'Slash',   'Enter'),
        4: ('Keypad8', 'Keypad5', 'Keypad4', 'Keypad6', 'Keypad1', 'Keypad2', 'Keypad3', 'KeypadEnter')}
BUTTONS = ('Up', 'Down', 'Left', 'Right', 'A', 'B', 'C', 'Start')
PAD_ONLY = ('X', 'Y', 'Z', 'Mode')
CONTROLLER = 'GPGX Genesis Controller'
# BizHawk's MAME core: one controller for every game, buttons named by MAME (puyopuy2's)
MAME = 'MAME Controller'
MAME_BUTTONS = {1: ('P1 Up', 'P1 Down', 'P1 Left', 'P1 Right', 'P1 Button 1', 'P1 Button 2', 'Coin 1', '1 Player Start'),
                2: ('P2 Up', 'P2 Down', 'P2 Left', 'P2 Right', 'P2 Button 1', 'P2 Button 2', 'Coin 2', '2 Players Start')}


def pad_part(default, n):
    """The default P1 bind's pad entries, renumbered from pad 1 to pad n."""
    parts = [p.strip() for p in default.split(',')]
    return [p.replace('X1 ', f'X{n} ').replace('J1 ', f'J{n} ')
            for p in parts if p[:3] in ('X1 ', 'J1 ')]


def binds(defaults, players):
    out = {}
    for port, n in enumerate(players, 1):
        for b, key in zip(BUTTONS + PAD_ONLY, KEYS[n] + (None,) * len(PAD_ONLY)):
            out[f'P{port} {b}'] = ', '.join(([key] if key else []) + pad_part(defaults[f'P1 {b}'], n))
    return out


def mame_binds(genesis):
    """The Genesis binds (less X/Y/Z/Mode) on the board's players 1 and 2."""
    return {name: genesis[f'P{port} {b}'] for port in (1, 2) for b, name in zip(BUTTONS, MAME_BUTTONS[port])}


def write(path, players, defaults):
    cfg = json.loads(path.read_text(encoding='utf-8-sig'))
    cfg['AcceptBackgroundInput'] = True
    cfg['AcceptBackgroundInputControllerOnly'] = False
    genesis = binds(defaults, players)
    cfg['AllTrollers'].setdefault(CONTROLLER, {}).update(genesis)
    cfg['AllTrollers'].setdefault(MAME, {}).update(mame_binds(genesis))
    path.write_text(json.dumps(cfg, indent=2, ensure_ascii=False), encoding='utf-8')


def main():
    root = Path(sys.argv[1])
    a, b = root / 'config.ini', root / 'config_B.ini'
    if not a.exists():
        sys.exit(f'no config.ini in {root}: start and close EmuHawk once first')
    if not b.exists():
        shutil.copy(a, b)
    # pad names from BizHawk's own default P1 bind (defctrl.json is not strict JSON)
    defaults = json.loads(a.read_text(encoding='utf-8-sig'))['AllTrollers'][CONTROLLER]
    assert all(pad_part(defaults[f'P1 {x}'], 1) for x in BUTTONS), 'config.ini P1 has no pad binds'
    write(a, (1, 2), defaults)
    write(b, (3, 4), defaults)
    print(f'bound players 1/2 in {a}, 3/4 in {b}')


if __name__ == '__main__':
    main()
