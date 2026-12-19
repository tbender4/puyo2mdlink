#!/usr/bin/env python3
"""Build Puyo Puyo 2 (Mega Drive) with the 4-player EXT-port link.

usage: build.py [--md ROM] [--arcade puyopuy2.zip] [-o OUT] [--bps [PATCH]]
       build.py --assemble   (after editing src/link.s or src/wire.s)

The build itself needs only Python: src/link.s is assembled ahead of time into
src/link.bin and src/link_syms.json, with zeros where the tiles drawn from the
MD ROM go, and the build writes those tiles in. --assemble needs GNU m68k
binutils: m68k-linux-gnu-as/ld/objcopy/nm on PATH, or on Windows inside WSL.
The arcade packet layer is copied from the user's arcade program ROM at build
time, so no Sega code or graphics live in this repo.
"""
import argparse, io, json, os, shlex, shutil, struct, subprocess, sys, tempfile, zipfile, zlib

HERE = os.path.dirname(os.path.abspath(__file__))
MD_ROM = os.path.join(HERE, 'Puyo Puyo 2 (Japan) (v1.1).md')    # the user's ROMs, next to this script
ARCADE_ZIP = os.path.join(HERE, 'puyopuy2.zip')
MD_CRC = 0x25b7b2aa
CHIPS = (('epr-17241.ic32', 0x1cad1149), ('epr-17240.ic31', 0xbeecf96d))   # arcade program, even/odd bytes
BASE = 0x120000            # link code; puyopuy2e uses 0x110000-0x118000
C2_BASE = 0x126000         # copied arcade blocks (the original ROM is free to 0x180000)
ENTRY = {name: BASE + 4 * i for i, name in enumerate(
    ('boot', 'waitvbl', 'vbl', 'tasks_pre', 'tasks_post', 'link_restart'))}
C2_RTS = BASE + 24         # 'rts' after the entry table

# Arcade code copied at build time. BLOCKS are copied whole; GAPS are C2 code the
# MD build dropped, spliced back in: tools/c2map.py --write plans each splice
# (MD jmp out, C2 code, jmp back) and the relocations into c2data.py.
BLOCKS = [
    (0x18386, 0x186e0),   # RX parser loop, packet builder, ring helpers, attack accumulators
    (0x0d42c, 0x0da74),   # in-match link tasks ($d42c control, $d504 panel), attack packets
    (0x1911a, 0x19318),   # field summary producer, 3P/4P mini field drawing
    (0x0e24a, 0x0e28a),   # panel label descriptors and one tile (pc-relative data)
    (0x064b2, 0x065e8),   # settings task: master's piece table and level to the slave (slot 6)
    (0x035c6, 0x03702),   # TEST MODE communication test screen loop and its status strings
    (0x031a0, 0x031f8),   # its page text up to the arcade's button lines (comm_enter adds the MD's)
]
DATA = [                  # tables inside the copied ranges (test_build: no dc.w elsewhere)
    (0x0d8ea, 0x0d95a),   # panel tile map
    (0x191aa, 0x191c2),   # mini field offsets
    (0x1926a, 0x192b2),   # mini field tile table
    (0x0e24a, 0x0e28a),   # panel labels
    (0x0368c, 0x03702),   # communication test status strings
    (0x031a0, 0x031f8),   # communication test page text
]
GAPS = [
    (0x4db4, 0x4df0),     # match start: install the $d42c and $d504 tasks
    (0x4f26, 0x4f2c), (0x5038, 0x503e), (0x5078, 0x507e),   # jsr $1911a: field summaries
    (0x532e, 0x5374), (0x53fa, 0x5436),   # round setup message (slot 8)
    (0x7f82, 0x7f98),     # ready object: wait for the peer's round start ($38)
    (0x7fda, 0x8006),     # ready object: button sends $78, or the peer's $78 starts us
    (0x801a, 0x8022),     # ready object: local $f8 = both ready ($d42c task waits for it)
    (0xc026, 0xc036),     # player topped out: message slot b
    (0xc32a, 0xc352),     # player task start: summary dirty bits
    (0xc63e, 0xc654),     # wait for the peer's slot c before continuing
    (0xdb24, 0xdb98), (0xdc82, 0xdd28),   # round result (slot d)
    (0xde7c, 0xdf36), (0xe186, 0xe196),   # round end sync (slot c); the arcade's coin continue ($e02c-$e110) is replaced by match_end_input
    (0xeb0a, 0xeb1c),     # linked slave: d3 = 2, d4 = 8 (its players are 3P/4P)
]
# Byte patches on copied C2 code: (C2 address, new bytes or ('jsr', symbol, bytes replaced)).
# No C2 bytes are kept here to check against: arcade_program() checks the ROM's CRCs instead.
PATCHES = [
    (0x7fdc, bytes.fromhex('0070')),   # andi.b #3,d0 on the pads: MD buttons A/B/C are bits 4-6
    # packet builder: queues up to 40 bytes below 228 pending, which can pass the
    # 255-byte ring; below 215 it cannot (214 + 40 = 254)
    (0x18580, bytes.fromhex('00d7')),
    # round end: the master's $4c carries its "match over" bit, the slave adopts it
    (0xde90, ('jsr', 'send_4c_master', 8)),
    (0xdebe, ('jsr', 'send_4c_slave', 8)),
    # settings task: clr.b $ffa055 would release the MD script's wait for the round;
    # clear a spare driver byte instead (the MD script never waits for this task)
    (0x6548, bytes.fromhex('00ffa571')),
    (0x65b0, bytes.fromhex('00ffa571')),
    # level select levels kept apart from the mailbox (a later $26 overwrites it), see lv_init
    (0x5350, ('jsr', 'lv_init', 6)),
    (0x5422, ('jsr', 'lv_move', 12)),
    (0xd468, ('jsr', 'send_38', 8)),
    # communication test: B resets the link (arcade: service button), Start exits (test button)
    (0x365a, bytes.fromhex('0839000400ffa1ad')),
    (0x3678, bytes.fromhex('02000080')),
    (0x35f4, bytes.fromhex('00f9')),     # line 1 OK: the plain "OK" at $36ed, the MD has no CRC
    (0x35cc, ('jsr', 'comm_role', 6)),   # MD only: show MASTER / SLAVE each frame, then the pad read
    (0x31bc, b'LINK'),                   # "BORD IS": no board on the MD, the line shows the link
    (0x31f7, b'\xff'),                   # page text ends before the arcade's button lines
    # arcade palette line 1 (green there) is red on the MD menu: its green is line 2
    (0x31a3, b'2'), (0x36ee, b'2'),      # title, "OK"
    (0x3638, bytes.fromhex('00c5')),     # TX / RX digits
]
# Not spliced, by choice: $627e (arcade coin/attract screen). Hooks in link.s instead:
# $7f0e carby_pos (the next aligned instruction is a pc-indexed table read), $6338
# round_hook, $6358 handicap_hook.
PAD_OK = set()   # C2 joypad reads checked by hand (arcade and MD pad bits differ)
# Hand-picked targets the alignment cannot give
TARGET_FIX = {
    0x181ea: ENTRY['link_restart'],   # C2 restarts the mailbox handshake
    0x18812: C2_RTS,                  # an rts after the C2 pump
    0x1afdc: C2_RTS,                  # status bits for the arcade lobby (cut from the MD); lost_check owns the byte
    0x1a788: 0,                       # link-down screen script; unreachable, see RELOC_FIX
    0x0e0e: 0xed2,                    # DMA queue (matched by bytes)
    0x1f374: 0x1b1b8,                 # sound call (81 of 82 call sites agree)
    0xa46e: 0x8a54,                   # task install: same code, MD task flags $f780
    0xa51c: 0x8b02,                   # task wait: same code, MD reads its own pad bits
    0x1f3ac: 0x1b1e8,                 # sound call (10 of 10 call sites agree)
    0xbd96: C2_RTS, 0x46a2: C2_RTS,   # bare rts stubs
    0x16ce: 'free_play',              # credit check: the MD has no coins
    0x1706: C2_RTS,                   # take a credit
    0x3538: 0x2f9a,                   # test menu pad read: the MD options' own
    0x18196: 'comm_reset',            # communication test reset: restart the link, stay on the screen
}
RELOC_FIX = {
    0x183bc: ('bra', ENTRY['link_restart']),   # beq $181ea: skip the link-down screen
    0x65b4: ('abs', 'slave_done'),             # slave's settings task end: refill the piece queues
    0x5042: ('bcc', 0xa164),                   # bcs.w $bd98: the MD's twin also clears $ffa026 first (pause off)
    0x35e6: ('bsr', 0x14a4),                   # text call; aligned with dead MD code at $2fca
}
# code addresses stored as data: the $d42c task's state table ($ffa506), 16 entries, all
# but state 11 an rts (C2 $e15a, MD $bb44)
LONGS = [(0xd4c4 + 4 * i, ('c2', 0xd95a) if i == 11 else 0xbb44) for i in range(16)]

try:
    from c2data import SPLICES, RELOCS
except ImportError:          # first run of tools/c2map.py --write
    SPLICES, RELOCS = [], []


def layout():
    """[(C2 lo, C2 hi, new address, MD return or None)] in ROM order."""
    at, out = C2_BASE, []
    for lo, hi in BLOCKS:
        out.append((lo, hi, at, None)); at += hi - lo
    for lo, hi, _, ret, _ in SPLICES:
        out.append((lo, hi, at, ret)); at += hi - lo + 6   # + jmp back
    return out


def c2(addr):
    """New address of a C2 address inside the copied code."""
    for lo, hi, at, _ in layout():
        if lo <= addr < hi:
            return at + addr - lo
    raise ValueError('C2 %x is not copied' % addr)


C2_SYMS = {'c2_parser': 0x18386, 'c2_builder': 0x1853c, 'c2_settings': 0x64b2,
           'c2_comm': 0x35c6, 'c2_comm_page': 0x31a0}

def jsr(a):
    return b'\x4e\xb9' + struct.pack('>I', a)


def jmp(a):
    return b'\x4e\xf9' + struct.pack('>I', a)


# (MD address, original bytes, new bytes)
def hooks(syms):
    return [
        (0x308, bytes.fromhex('610000b8027cf8ff'), jsr(ENTRY['boot']) + b'\x4e\x71'),
        (0x376, bytes.fromhex('41f900ffa060'), jmp(ENTRY['waitvbl'])),
        (0x750, bytes.fromhex('4eb90001b0fe'), jsr(ENTRY['vbl'])),
        (0x70, bytes.fromhex('00000800'), struct.pack('>I', syms['hint_hook'])),  # level 4 vector: rtr stub
        (0x89b2, bytes.fromhex('41f900ffd000'), jsr(ENTRY['tasks_pre'])),
        (0x89ec, bytes.fromhex('203900ffa184'), jmp(ENTRY['tasks_post'])),
        (0x161b6, bytes.fromhex('000163e0'), struct.pack('>I', syms['vs_script'])),  # 2P VS menu entry
        (0x1cbe0, bytes.fromhex('00008978'), struct.pack('>I', syms['vs_gate'])),  # mode menu: call vs_gate, not the fade
        (0x1dab4, bytes.fromhex('123900fff071'), jmp(syms['menu_input'])),  # mode menu pad read: LINK toggle
        (0x2c71a, bytes.fromhex('0002c776'), struct.pack('>I', syms['link_sign'])),  # sprite group $78 entry 0
        (0x24fc6, bytes.fromhex('123900fff071'), jmp(syms['rule_input'])),  # rule select input
        (0xba94, bytes.fromhex('103900fff071'), jmp(syms['match_end_input'])),  # match end countdown
        (0x500, bytes.fromhex('4a3900ffa026'), jsr(syms['pause_gate'])),  # linked 4P: pause both
        (0x58c, bytes.fromhex('4a3900ffa026'), jsr(syms['unpause_gate'])),  # linked 4P: unpause both
        (0x16430, bytes.fromhex('00016a20'), struct.pack('>I', syms['rule_hook'])),  # script: rule select result
        (0x4ad2, bytes.fromhex('45fa011a6100011e'), jmp(syms['round_hook']) + bytes.fromhex('4e71')),
        (0x4ae4, bytes.fromhex('74040c39000500ff480e'), jmp(syms['handicap_hook']) + bytes.fromhex('4e714e71')),
        (0xbe4, bytes.fromhex('0202000c6704020000cf'), jsr(syms['pad_probe']) + bytes.fromhex('4e714e71')),  # pad read: keep the TH-low bits
        (0x16e4e, bytes.fromhex('13fc000400ff'), jmp(syms['link_count'])),  # 4P start: players from both consoles' pads
        (0x15e94, bytes.fromhex('0839000000ffa13f'), jmp(syms['join_check']) + bytes.fromhex('4e71')),  # 1P join-in check: pull-in
        (0x166c0, bytes.fromhex('000163e0'), struct.pack('>I', syms['vs_script'])),  # join-in script's goto 2P VS
        (0x653a, bytes.fromhex('7000103900ffa13002000003e708'), jsr(syms['carby_pos']) + bytes.fromhex('4e71') * 4),  # Carbuncle on the 4P bar
        (0x2862, bytes.fromhex('24416100ec10'), jsr(syms['option_page'])),  # GAME OPTION page: credit icon
        # I/O TEST gets COMMUNICATION TEST as item 3; the secret BATTLE MODE moves to item 4, row 6
        (0x26e4, bytes.fromhex('0c0200036400fcc6'), jmp(syms['io_select']) + bytes.fromhex('4e71')),
        (0x282d, b'\x03', b'\x04'),               # I/O TEST items
        (0x2dc2, bytes.fromhex('c536'), bytes.fromhex('c636')),   # BATTLE MODE value position
        # left/right value table of I/O TEST, one entry per item: into dead MD code (the MD's
        # cut-down copy of the arcade test loop, unreferenced) as item 4 needs a fifth entry
        (0x2fc4, bytes.fromhex('4eb900008aec6100ffce103900ffa1ad020000f0'), bytes(16) + bytes.fromhex('48120001')),
        (0x25b2, bytes.fromhex('067c'), bytes.fromhex('0a12')),   # lea $2c2e(pc) -> $2fc4
    ] + [(at, bytes.fromhex(old), jmp(c2(lo))) for lo, hi, at, ret, old in SPLICES]


# Sign over the 2P Carbuncle on the mode menu (link_sign in link.s): one line of 88 x 16
# pixels per state (the gap between the menu title and the Carbuncles' ears is 27 pixels),
# in the MD's own 8x8 text font (white 15, its own edge 1). Tiles in the order of the sign's
# sprite list: two 4x2 sprites then a 3x2, each column-major.
# One state per text and player count 2-4 (both consoles' pads), in link_menu's order.
SIGN_TEXT = ("^ %dP LINK", "%dP WAITING", "%dP READY!", "%dP JOIN!")
# '^' in SIGN_TEXT: the mode menu's arrow (LZ stream 0xfbf8f, tiles 0-1 rows 2-13: 8 x 12,
# pointing left; the menu flips it) turned to point up, 12 x 8; outline 1, fill made 15
ARROW_STREAM = 0xfbf8f
# The MD's text font: LZ stream 0x83438 of the MD ROM, '0'-'9' at tile 128, 'A'-'Z' at 138.
# It has no '!': this one is drawn from its ':' and 'I' strokes.
FONT_STREAM = 0x83438
BANG = ("..ff1...", "..ff1...", "..ff1...", "..ff1...", "..111...", "..ff1...", "..111...", "........")


def lz_unpack(p, a):
    """Compile LZ (MD 0x1cc4 = C2 0x1e72, as puyopuy2e tools/lz.py): 0 ends; 1-0x7f literals;
    0x80|k, b: k+3 bytes from the 256-byte ring at pos-b-1."""
    ring, pos, out = bytearray(256), 0, bytearray()
    while p[a]:
        n = p[a]; a += 1
        if n < 0x80:
            for c in p[a:a + n]:
                out.append(c); ring[pos] = c; pos = (pos + 1) & 255
            a += n
        else:
            src = (pos - p[a] - 1) & 255; a += 1
            for _ in range((n & 0x7f) + 3):
                c = ring[src]; out.append(c); ring[pos] = c; pos = (pos + 1) & 255; src = (src + 1) & 255
    return bytes(out)


def md_font(md):
    d = lz_unpack(md, FONT_STREAM)
    def glyph(t):
        return [[d[t * 32 + y * 4 + x // 2] >> (4 if x % 2 == 0 else 0) & 15 for x in range(8)] for y in range(8)]
    g = {chr(48 + i): glyph(128 + i) for i in range(10)}
    g.update({chr(65 + i): glyph(138 + i) for i in range(26)})
    g[' '] = [[0] * 8 for _ in range(8)]
    g['!'] = [[{'f': 15, '1': 1, '.': 0}[c] for c in r] for r in BANG]
    a = lz_unpack(md, ARROW_STREAM)
    rows = [[a[y * 4 + x // 2] >> (4 if x % 2 == 0 else 0) & 15 for x in range(8)] for y in range(2, 14)]
    g['^'] = [[15 if rows[x][y] > 1 else rows[x][y] for x in range(12)] for y in range(8)]
    return g


def line_image(font, text, w=88):
    """w x 16 pixels of one line, glyph rows 4-11, centred."""
    img = [[0] * w for _ in range(16)]
    x = (w - sum(len(font[ch][0]) for ch in text)) // 2
    assert x >= 0, 'text wider than the line: ' + text
    for ch in text:
        for y, row in enumerate(font[ch]):
            img[4 + y][x:x + len(row)] = row
        x += len(row)
    return img


def tile(img, tx, ty):
    return b''.join(bytes(r[i] << 4 | r[i + 1] for i in range(0, 8, 2))
                    for r in (row[tx * 8:tx * 8 + 8] for row in img[ty * 8:ty * 8 + 8]))


def sign_tiles(font):
    out = bytearray()
    for text in (t % n for t in SIGN_TEXT for n in (2, 3, 4)):
        img = line_image(font, text)
        for sx, w in ((0, 4), (4, 4), (8, 3)):
            for tx in range(sx, sx + w):
                for ty in range(2):
                    out += tile(img, tx, ty)
    return bytes(out)


def lost_tiles(font):
    """LINK LOST for lost_screen at twice the size: 18 x 4 tiles, row by row."""
    img = [[v for v in row for _ in (0, 1)] for row in line_image(font, 'LINK LOST', 72) for _ in (0, 1)]
    return b''.join(tile(img, tx, ty) for ty in range(4) for tx in range(18))


# Credit on the MD GAME OPTION page, as puyopuy2e's menu credits: an 8x8 X icon (drawn from x 1,
# outlined like the font) at tile $0f4 (blank on that page; byte $f4 in the text draws it), then
# the handle, on row 26 from column 29 (puyopuy2e's third credit line).
CREDIT_ICON = ('###..#', '.##.#.', '..##..', '..##..', '.#.##.', '#..###', '......')
CREDIT_HANDLE = b'TBENDER95'
CREDIT_ROW, CREDIT_COL = 26, 29
OPTION_PAGES = 0x2882       # MD: longs, the GAME OPTION pages' text lists; entry 0 = the first page
IO_ROW = 5                  # I/O TEST: COMMUNICATION TEST's row; BATTLE MODE goes one below


def pad(at, lst):
    """lst padded so the next entry starts on a word"""
    return lst + b'\x00' if (at + len(lst)) & 1 else lst


def io_list(md, at):
    """I/O TEST's text list for address at, COMMUNICATION TEST added; then the BATTLE MODE line
    (drawn from right after the list, $2876) a row lower. Returns (list, [(offset, MD source, n)])."""
    src = struct.unpack_from('>I', md, OPTION_PAGES + 4)[0]
    end = md.index(0xff, src)
    bsrc = end + 1 + ((end + 1) & 1)           # BATTLE MODE: position word, text, ff
    assert md[bsrc:bsrc + 2] == bytes([IO_ROW, 8]), 'unexpected BATTLE MODE line'
    lst = pad(at, md[src:end] + b'\xfe')
    lst = pad(at, lst + struct.pack('>H', 0x100 * IO_ROW + 8) + b'COMMUNICATION TEST\xff')
    btext = md.index(0xff, bsrc + 2) - (bsrc + 2)
    copies = [(0, src, end - src), (len(lst) + 2, bsrc + 2, btext)]
    lst += struct.pack('>H', 0x100 * (IO_ROW + 1) + 8) + md[bsrc + 2:bsrc + 2 + btext] + b'\xff'
    return lst, copies


def credit_tile():
    g = [[0] * 8 for _ in range(8)]
    for y, line in enumerate(CREDIT_ICON):
        for x, ch in enumerate(line):
            if ch == '#':
                g[y][x + 1] = 15
    g = [[v or (1 if any(g[yy][xx] == 15 for yy in range(max(0, y - 1), min(8, y + 2))
                         for xx in range(max(0, x - 1), min(8, x + 2))) else 0)
          for x, v in enumerate(row)] for y, row in enumerate(g)]
    return tile(g, 0, 0)


def credit_list(prog, list_ptr, at, row=CREDIT_ROW, col=CREDIT_COL, icon=0xf4):
    """the menu text list the long at list_ptr points to, copied for address at with the credit
    line added (icon: the text byte that draws the icon tile; the MD and C2 menus share the format)"""
    src = struct.unpack_from('>I', prog, list_ptr)[0]
    lst = pad(at, bytes(prog[src:prog.index(0xff, src)]) + b'\xfe')
    return lst + struct.pack('>H', 0x80 * row + 2 * col) + b'^3' + bytes([icon]) + b'^3' + CREDIT_HANDLE + b'\xff'


def run_tool(tool, args, cwd):
    """Run an m68k binutils tool natively or through WSL."""
    native = shutil.which('m68k-linux-gnu-' + tool)
    if native:
        cmd = [native] + args
    elif os.name == 'nt' and shutil.which('wsl'):
        wsl_cwd = subprocess.run(['wsl', 'wslpath', '-a', cwd.replace('\\', '/')],
                                 capture_output=True, text=True, check=True).stdout.strip()
        cmd = ['wsl', '--', 'bash', '-c', 'cd %s && PATH="$HOME/m68k/bin:$PATH" m68k-linux-gnu-%s %s'
               % (shlex.quote(wsl_cwd), tool, ' '.join(map(shlex.quote, args)))]
    else:
        sys.exit('m68k-linux-gnu-%s not found (see README)' % tool)
    r = subprocess.run(cmd, cwd=cwd if native else None, capture_output=True, text=True)  # WSL keeps a Windows cwd busy
    if r.returncode:
        sys.exit('%s failed: %s' % (tool, r.stderr or r.stdout))
    return r.stdout


# .incbin files of link.s: symbol at their start, size. Assembled as zeros (the sizes are
# fixed, so the code around them does not move); the build fills them from the MD ROM.
TILES = {'sign.bin': ('sign_tiles', len(SIGN_TEXT) * 3 * 22 * 32),
         'lost.bin': ('lost_tiles', 18 * 4 * 32),
         'credit.bin': ('credit_tile', 32)}
LINK_BIN = os.path.join(HERE, 'src', 'link.bin')
LINK_SYMS = os.path.join(HERE, 'src', 'link_syms.json')


def assemble(src=os.path.join(HERE, 'src', 'link.s')):
    """link.s -> (code with zeroed tiles, symbols); needs m68k binutils"""
    with tempfile.TemporaryDirectory() as tmp:
        shutil.copy(src, os.path.join(tmp, 'link.s'))
        shutil.copy(os.path.join(HERE, 'src', 'wire.s'), tmp)   # .include'd
        for name, (_, size) in TILES.items():
            open(os.path.join(tmp, name), 'wb').write(bytes(size))
        syms = []
        for name, addr in C2_SYMS.items():
            syms += ['--defsym', '%s=0x%x' % (name, c2(addr))]
        run_tool('as', ['-m68000', '--register-prefix-optional', '-o', 'link.o'] + syms + ['link.s'], tmp)
        run_tool('ld', ['-e', '0x%x' % BASE, '-Ttext=0x%x' % BASE, '-o', 'link.elf', 'link.o'], tmp)
        run_tool('objcopy', ['-O', 'binary', 'link.elf', 'link.bin'], tmp)
        syms = {}
        for line in run_tool('nm', ['link.elf'], tmp).splitlines():
            addr, _, name = line.split()
            syms[name] = int(addr, 16)
        return open(os.path.join(tmp, 'link.bin'), 'rb').read(), syms


def arcade_program(path):
    z = zipfile.ZipFile(path)
    even, odd = (z.read(name) for name, _ in CHIPS)
    # the MAME set's CRCs: every C2 address and patch here assumes exactly these ROMs
    assert (zlib.crc32(even), zlib.crc32(odd)) == tuple(crc for _, crc in CHIPS), 'not the puyopuy2 program ROMs'
    prog = bytearray(len(even) * 2)
    prog[0::2], prog[1::2] = even, odd
    return prog


def c2_blocks(prog, syms):
    """Copied C2 code with relocations applied, then the jmp veneers."""
    out = bytearray()
    for lo, hi, at, ret in layout():
        out += prog[lo:hi]
        if ret is not None:
            out += jmp(ret)
    for addr, new in PATCHES:
        o = c2(addr) - C2_BASE
        if isinstance(new, tuple):   # ('jsr', symbol, bytes replaced), padded with nops
            new = jsr(syms[new[1]]) + bytes.fromhex('4e71') * ((new[2] - 6) // 2)
        out[o:o + len(new)] = new
    end = C2_BASE + len(out)
    veneers = {}
    def far(target):  # address of a 'jmp target' veneer
        if target not in veneers:
            veneers[target] = end + 6 * len(veneers)
        return veneers[target]
    hooked = {a + i for a, new in PATCHES if isinstance(new, tuple)   # the jsr patch replaces these
              for i in range(0, new[2], 2)}
    for addr, kind, target in list(RELOCS) + [(a, 'long', t) for a, t in LONGS]:
        if addr in hooked:
            continue
        o = c2(addr) - C2_BASE
        if isinstance(target, tuple):
            target = c2(target[1])
        elif isinstance(target, str):
            target = syms[target]
        if kind in ('abs', 'long'):
            struct.pack_into('>I', out, o + (2 if kind == 'abs' else 0), target)
            continue
        if kind == 'pc16':
            struct.pack_into('>h', out, o + 2, target - (C2_BASE + o + 2))
            continue
        want = 0x61 if kind == 'bsr' else None
        assert out[o + 1] == 0 and (out[o] == want if want else out[o] & 0xf0 == 0x60 and out[o] != 0x61), \
            'expected a 16-bit %s at %x' % (kind, addr)
        if kind == 'bra':
            out[o] = 0x60
        disp = target - (C2_BASE + o + 2)
        if not -0x8000 <= disp < 0x8000:
            disp = far(target) - (C2_BASE + o + 2)
        struct.pack_into('>h', out, o + 2, disp)
    for target in veneers:
        out += jmp(target)
    return bytes(out)


def md_checksum(rom):
    return sum(struct.unpack('>%dH' % ((len(rom) - 0x200) // 2), rom[0x200:])) & 0xffff


def link_code(md):
    """the committed link code with the tiles drawn from the MD ROM written in"""
    code = bytearray(open(LINK_BIN, 'rb').read())
    syms = json.load(open(LINK_SYMS))
    font = md_font(md)
    tiles = {'sign.bin': sign_tiles(font), 'lost.bin': lost_tiles(font), 'credit.bin': credit_tile()}
    for name, (sym, size) in TILES.items():
        o = syms[sym] - BASE
        assert len(tiles[name]) == size and code[o:o + size] == bytes(size), name + ': reassemble (build.py --assemble)'
        code[o:o + size] = tiles[name]
    return bytes(code), syms


def build(md, prog):
    assert zlib.crc32(md) == MD_CRC, 'not Puyo Puyo 2 (Japan) (v1.1)'
    rom = bytearray(md)
    code, syms = link_code(md)
    assert len(code) <= C2_BASE - BASE, 'link code overlaps the arcade blocks'
    blocks = c2_blocks(prog, syms)
    end = C2_BASE + len(blocks)
    assert len(rom) >= end and all(b == 0xff for b in rom[BASE:end]), 'target area not free'
    rom[BASE:BASE + len(code)] = code
    rom[C2_BASE:end] = blocks
    at = end + (end & 1)
    credits = credit_list(md, OPTION_PAGES, at)
    assert all(b == 0xff for b in rom[at:at + len(credits)]), 'no room for the options credit'
    rom[at:at + len(credits)] = credits
    struct.pack_into('>I', rom, OPTION_PAGES, at)
    at += len(credits) + ((at + len(credits)) & 1)
    io, _ = io_list(md, at)
    assert all(b == 0xff for b in rom[at:at + len(io)]), 'no room for the I/O TEST list'
    rom[at:at + len(io)] = io
    assert struct.unpack_from('>I', rom, OPTION_PAGES + 4)[0] == 0x29d0
    struct.pack_into('>I', rom, OPTION_PAGES + 4, at)
    for addr, old, new in hooks(syms):
        assert rom[addr:addr + len(old)] == old, 'unexpected bytes at %x' % addr
        rom[addr:addr + len(new)] = new
    struct.pack_into('>H', rom, 0x18e, md_checksum(rom))
    return bytes(rom), syms


def bps_patch(md, prog, rom):
    """BPS from base.bin (MD ROM + epr-17241 + epr-17240, as tools/patch.sh joins them) to rom.
    Bytes still as the arcade had them are SourceCopy from the chips, so no C2 code is in it;
    the options text credit_list copies comes from the MD part the same way."""
    sys.path.insert(0, os.path.join(HERE, 'tools'))
    import bps
    half = len(prog) // 2
    base = md + prog[0::2] + prog[1::2]
    copies = {at + i: len(md) + (lo + i) // 2 + half * ((lo + i) & 1)
              for lo, hi, at, _ in layout() for i in range(hi - lo) if rom[at + i] == prog[lo + i]}
    src, at = struct.unpack_from('>I', md, OPTION_PAGES)[0], struct.unpack_from('>I', rom, OPTION_PAGES)[0]
    copies.update((at + i, src + i) for i in range(md.index(0xff, src) - src))   # credit_list's MD text
    at = struct.unpack_from('>I', rom, OPTION_PAGES + 4)[0]
    copies.update((at + o + i, s + i) for o, s, n in io_list(md, at)[1] for i in range(n))   # I/O TEST's MD text
    item = b'COMMUNICATION TEST'
    o, s = rom.index(item, at), prog.index(item)
    copies.update((o + i, len(md) + (s + i) // 2 + half * ((s + i) & 1)) for i in range(len(item)))   # its new item
    patch = bps.encode(base, rom, copies)
    out = io.BytesIO()
    bps.apply(base, patch, out)
    assert out.getvalue() == rom, 'BPS round trip failed'
    return patch


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--md', default=MD_ROM)
    ap.add_argument('--arcade', default=ARCADE_ZIP)
    ap.add_argument('-o', '--out', default=os.path.join(HERE, 'out', 'puyo2_link.md'))
    ap.add_argument('--assemble', action='store_true', help='reassemble src/link.s (needs m68k binutils)')
    ap.add_argument('--bps', nargs='?', const=os.path.join(HERE, 'out', 'puyo2mdlink.bps'),
                    help='also write the release patch (default out/puyo2mdlink.bps)')
    a = ap.parse_args()
    if a.assemble:
        code, syms = assemble()
        open(LINK_BIN, 'wb').write(code)
        json.dump(dict(sorted(syms.items())), open(LINK_SYMS, 'w'), indent=0)
        print('wrote', LINK_BIN, 'and', LINK_SYMS)
        return
    md, prog = open(a.md, 'rb').read(), arcade_program(a.arcade)
    rom, _ = build(md, prog)
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    open(a.out, 'wb').write(rom)
    print('wrote', a.out)
    if a.bps:
        patch = bps_patch(md, prog, rom)
        open(a.bps, 'wb').write(patch)
        print('wrote', a.bps, len(patch), 'bytes')


if __name__ == '__main__':
    main()
