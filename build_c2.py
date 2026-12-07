#!/usr/bin/env python3
"""Puyo Puyo 2 (Sega C2): 4-player link over the CN2 header, no daughterboard.

    build_c2.py              -> out/c2/epr-17241.ic32, epr-17240.ic31 (program EPROMs)
                                and out/c2/puyopuy2.zip (the MAME set with them, for MAME/BizHawk)
    build_c2.py --bps        also out/puyo2c2link.zip: one BPS per EPROM
    build_c2.py --assemble   (after editing src/c2link.s or src/wire.s)

src/c2link.s is assembled ahead of time into src/c2link.bin and src/c2link_syms.json
(like the MD build's link.bin), so the build itself needs only Python and the
MAME puyopuy2 set."""
import argparse, io, json, os, shutil, struct, sys, tempfile, zipfile
import build
from build import HERE, CHIPS, ARCADE_ZIP, arcade_program, run_tool, jmp, jsr

BASE = 0x2ea90             # free in the Japanese and English programs ($2ea84-$2ffff)
# mame/c2link/init.lua and bizhawk/md4plink.lua spot the build by BASE; init.lua reads OUT_INV at $8ff
END = 0x30000
C2_BIN = os.path.join(HERE, 'src', 'c2link.bin')
C2_SYMS = os.path.join(HERE, 'src', 'c2link_syms.json')
ENTRY = {name: BASE + 4 * i for i, name in enumerate(   # c2link.s entry table order
    ('waitvbl_hook', 'vbl_hook', 'tasks_pre', 'link_restart', 'link_task', 'hint_hook', 'link_init'))}


def assemble():
    """c2link.s -> (code, symbols); needs m68k binutils"""
    with tempfile.TemporaryDirectory() as tmp:
        for f in ('c2link.s', 'wire.s'):
            shutil.copy(os.path.join(HERE, 'src', f), tmp)
        run_tool('as', ['-m68000', '--register-prefix-optional', '-o', 'c2link.o', 'c2link.s'], tmp)
        run_tool('ld', ['-e', '0x%x' % BASE, '-Ttext=0x%x' % BASE, '-o', 'c2link.elf', 'c2link.o'], tmp)
        run_tool('objcopy', ['-O', 'binary', 'c2link.elf', 'c2link.bin'], tmp)
        syms = {}
        for line in run_tool('nm', ['c2link.elf'], tmp).splitlines():
            addr, _, name = line.split()
            syms[name] = int(addr, 16)
        return open(os.path.join(tmp, 'c2link.bin'), 'rb').read(), syms


# (program address, original bytes, new bytes)
def hooks(syms):
    return [
        (0x70, bytes.fromhex('00000682'), struct.pack('>I', ENTRY['hint_hook'])),  # level 4 vector, was rtr
        (0x280, bytes.fromhex('41f900ffa060'), jmp(ENTRY['waitvbl_hook'])),       # main loop VBlank wait
        (0x3e6, bytes.fromhex('4eb900018196'), jsr(ENTRY['link_init'])),          # boot: link entry
        (0x5d4, bytes.fromhex('4eb9000186e0'), jsr(ENTRY['vbl_hook'])),           # VBlank ISR: the mailbox pump
        # boot's port D setup (move.b #$b0,$840007): leave the strobe out (bit 4) released,
        # so the peer does not read us as present before the election
        (0x8ff, b'\xb0', bytes([0xa0 | (1 ^ syms['OUT_INV']) << 4])),
        (0xa38e, bytes.fromhex('41f900ffa580'), jsr(ENTRY['tasks_pre'])),         # scheduler, before TCB_RX
        (0x181ea, bytes.fromhex('427900ffa520'), jmp(ENTRY['link_restart'])),     # link restart
        (0x18236, bytes.fromhex('13fc00010088'), jmp(ENTRY['link_task'])),        # TCB_RX: daughterboard handshake
        (0x18580, bytes.fromhex('00e4'), bytes.fromhex('00d7')),   # builder limit: the stock 228 can overflow the ring
    ]


# Credit in TEST MODE's TEST SYSTEM menu, where puyopuy2e puts its second credit line: the X icon
# then the handle at row 22, column 29. The menu's graphics list (bank $80000, word 28 of its
# offset table) loads the colour bars at tile $500; a copy of it in the bank's free space also
# loads the icon to tile $518 (text byte $98), as a literal-only LZ stream.
MENU_LIST = 0x2b2c          # long: the TEST SYSTEM text list
GFX_BANK, GFX_SLOT, GFX_FREE = 0x80000, 0x80038, 0x8ef60
CREDIT_ROW, CREDIT_COL = 22, 29


def credit(prog, at):
    """the TEST SYSTEM list copied to at with the credit line, and the icon's graphics list.
    Returns {changed address: stock address it copies} (the copied menu text, for the BPS)."""
    src = struct.unpack_from('>I', prog, MENU_LIST)[0]
    n = prog.index(0xff, src) - src
    lst = build.credit_list(prog, MENU_LIST, at, CREDIT_ROW, CREDIT_COL, 0x98)
    assert all(b == 0xff for b in prog[at:at + len(lst)]) and at + len(lst) <= END, 'no room for the menu credit'
    prog[at:at + len(lst)] = lst
    struct.pack_into('>I', prog, MENU_LIST, at)
    old = GFX_BANK + struct.unpack_from('>H', prog, GFX_SLOT)[0]
    assert prog[old + 6:old + 8] == b'\xff\xff', 'unexpected menu graphics list'
    tile = build.credit_tile()
    gfx = prog[old:old + 6] + bytes([0xc0, 0]) + struct.pack('>HH', 0x18 * 32, (GFX_FREE + 14) & 0xffff) \
        + b'\xff\xff' + bytes([len(tile)]) + tile + b'\x00'
    assert all(b == 0xff for b in prog[GFX_FREE - 1:GFX_FREE + len(gfx) + 1]), 'menu graphics: no room'
    prog[GFX_FREE:GFX_FREE + len(gfx)] = gfx
    struct.pack_into('>H', prog, GFX_SLOT, GFX_FREE & 0xffff)
    return {at + i: src + i for i in range(n)}


def update_checksums(prog):
    """16-bit EPROM checksums at $1f8 (IC32) and $1fa (IC31), for TEST MODE's memory test
    (puyopuy2e tools/build.py)"""
    sums = [sum((prog[a] << 8) | prog[a + 2] for a in range(off, len(prog), 4)
                if not (0x1f8 <= a < 0x200)) & 0xffff for off in (0, 1)]
    prog[0x1f8:0x1fc] = struct.pack('>HH', *sums)


def build_c2(prog):
    stock = bytes(prog)
    prog = bytearray(prog)
    code = open(C2_BIN, 'rb').read()
    syms = json.load(open(C2_SYMS))
    assert all(syms[n] == a + 2 + struct.unpack_from('>h', code, a - BASE + 2)[0]
               for n, a in ENTRY.items()), 'entry table'
    assert BASE + len(code) <= END and all(b == 0xff for b in prog[BASE:BASE + len(code)]), 'target area not free'
    prog[BASE:BASE + len(code)] = code
    hk = hooks(syms)
    for addr, old, new in hk:
        assert prog[addr:addr + len(old)] == old, 'unexpected bytes at %x' % addr
        prog[addr:addr + len(new)] = new
    at = BASE + len(code) + (len(code) & 1)
    copies = credit(prog, at)
    update_checksums(prog)
    # Nothing else may change: the protection check ($18824-$1889a, its tables) and the
    # anti-tamper check ($1b090) must stay byte-identical, or garbage silently turns off.
    allowed = {a + i for a, _, new in hk for i in range(len(new))} | set(range(0x1f8, 0x1fc)) \
        | set(range(at, END)) | set(range(MENU_LIST, MENU_LIST + 4)) | {GFX_SLOT, GFX_SLOT + 1} \
        | set(range(GFX_FREE, GFX_FREE + 64))
    assert all(stock[i] == prog[i] for i in range(len(prog))
               if not (BASE <= i < BASE + len(code) or i in allowed)), 'a byte outside the hooks changed'
    return prog, copies


def chips(prog):
    return {name: bytes(prog[i::2]) for i, (name, _) in enumerate(CHIPS)}


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--arcade', default=ARCADE_ZIP)
    ap.add_argument('-o', '--out', default=os.path.join(HERE, 'out', 'c2'))
    ap.add_argument('--assemble', action='store_true', help='reassemble src/c2link.s (needs m68k binutils)')
    ap.add_argument('--bps', nargs='?', const=os.path.join(HERE, 'out', 'puyo2c2link.zip'),
                    help='also write the release zip of BPS patches (default out/puyo2c2link.zip)')
    a = ap.parse_args()
    if a.assemble:
        code, syms = assemble()
        open(C2_BIN, 'wb').write(code)
        json.dump(dict(sorted(syms.items())), open(C2_SYMS, 'w'), indent=0)
        print('wrote', C2_BIN, 'and', C2_SYMS, '(%d bytes)' % len(code))
        return
    stock = arcade_program(a.arcade)
    prog, copies = build_c2(stock)
    os.makedirs(a.out, exist_ok=True)
    new = chips(prog)
    for name, data in new.items():
        open(os.path.join(a.out, name), 'wb').write(data)
    with zipfile.ZipFile(a.arcade) as src, \
            zipfile.ZipFile(os.path.join(a.out, 'puyopuy2.zip'), 'w', zipfile.ZIP_DEFLATED) as z:
        for n in src.namelist():   # the board's other ROMs as they are
            z.writestr(n, new.get(n) or src.read(n))
    print('wrote', a.out)
    if a.bps:
        sys.path.insert(0, os.path.join(HERE, 'tools'))
        import bps
        old, new = chips(stock), chips(prog)
        with zipfile.ZipFile(a.bps, 'w', zipfile.ZIP_DEFLATED) as z:
            for odd, name in enumerate(old):
                half = {t // 2: f // 2 for t, f in copies.items() if t & 1 == f & 1 == odd}   # the copied menu text
                patch = bps.encode(old[name], new[name], half)
                buf = io.BytesIO()
                bps.apply(old[name], patch, buf)
                assert buf.getvalue() == new[name], 'BPS round trip failed: ' + name
                z.writestr(name + '.bps', patch)
        print('wrote', a.bps)


if __name__ == '__main__':
    main()
