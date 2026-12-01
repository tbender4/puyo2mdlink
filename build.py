#!/usr/bin/env python3
"""Build Puyo Puyo 2 (Mega Drive) with the 4-player EXT-port link.

usage: build.py [--md ROM] [--arcade puyopuy2.zip] [-o OUT]

Needs GNU m68k binutils: m68k-linux-gnu-as/ld/objcopy/nm on PATH (Linux), or on
Windows the same tools inside WSL (see README). The arcade packet layer is
copied from the user's arcade program ROM at build time, so no Sega code
lives in this repo.
"""
import argparse, os, shlex, shutil, struct, subprocess, sys, tempfile, zipfile, zlib

HERE = os.path.dirname(os.path.abspath(__file__))
MD_ROM = os.path.join(HERE, '..', 'puyopuy2e', 'Puyo Puyo 2 (Japan) (v1.1).md')
ARCADE_ZIP = os.path.join(HERE, '..', 'puyopuy2e', 'puyopuy2.zip')
BASE = 0x120000            # link code; puyopuy2e uses 0x110000-0x118000
C2_BASE = 0x121000         # copied arcade blocks
ENTRY = {name: BASE + 4 * i for i, name in enumerate(
    ('boot', 'waitvbl', 'vbl', 'tasks_pre', 'tasks_post', 'link_restart'))}
C2_RTS = BASE + 24         # 'rts' after the entry table

# arcade blocks: C2 $18386-$186e0 (RX parser loop, packet builder, ring
# helpers, attack accumulators) and $1afdc-$1b04c (local status byte)
PARSER = (0x18386, 0x186e0)
STATUS = (0x1afdc, 0x1b04c)
C2_ADDR = {PARSER[0]: C2_BASE, STATUS[0]: C2_BASE + PARSER[1] - PARSER[0]}
C2_BUILDER = C2_BASE + 0x1853c - PARSER[0]

# (C2 instruction address, kind, new target). Every reference that leaves the
# copied blocks; tests/test_build.py rechecks this list with a disassembler.
RELOCS = [
    (0x18386, 'abs', C2_ADDR[STATUS[0]]),   # C2 target $1afdc: status byte
    (0x1838c, 'abs', 0x8aec),               # C2 target $a506: task yield
    (0x183bc, 'bra', ENTRY['link_restart']),  # C2 target $181ea; link-down screen skipped
    (0x183d2, 'bra', ENTRY['link_restart']),  # C2 target $181ea
    (0x183de, 'bcc', C2_RTS),               # early exits to $18812 (rts)
    (0x1842e, 'bcc', C2_RTS),
    (0x18550, 'bcc', C2_RTS),
    (0x1855c, 'bcc', C2_RTS),
    (0x18586, 'bcc', C2_RTS),
]

# (MD address, original bytes, new bytes)
def hooks():
    jsr = lambda a: b'\x4e\xb9' + struct.pack('>I', a)
    jmp = lambda a: b'\x4e\xf9' + struct.pack('>I', a)
    return [
        (0x308, bytes.fromhex('610000b8027cf8ff'), jsr(ENTRY['boot']) + b'\x4e\x71'),
        (0x376, bytes.fromhex('41f900ffa060'), jmp(ENTRY['waitvbl'])),
        (0x750, bytes.fromhex('4eb90001b0fe'), jsr(ENTRY['vbl'])),
        (0x89b2, bytes.fromhex('41f900ffd000'), jsr(ENTRY['tasks_pre'])),
        (0x89ec, bytes.fromhex('203900ffa184'), jmp(ENTRY['tasks_post'])),
    ]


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


def assemble(src):
    with tempfile.TemporaryDirectory() as tmp:
        shutil.copy(src, os.path.join(tmp, 'link.s'))
        syms = ['--defsym', 'c2_parser=0x%x' % C2_BASE, '--defsym', 'c2_builder=0x%x' % C2_BUILDER]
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
    even, odd = z.read('epr-17241.ic32'), z.read('epr-17240.ic31')
    prog = bytearray(len(even) * 2)
    prog[0::2], prog[1::2] = even, odd
    assert (zlib.crc32(prog[0::2]), zlib.crc32(prog[1::2])) == (0x1cad1149, 0xbeecf96d), 'not the puyopuy2 program ROMs'
    return prog


def c2_blocks(prog):
    out = bytearray()
    for lo, hi in (PARSER, STATUS):
        out += prog[lo:hi]
    def at(c2):  # offset in out of a C2 address
        for lo, hi in (PARSER, STATUS):
            if lo <= c2 < hi:
                return C2_ADDR[lo] - C2_BASE + c2 - lo
        raise ValueError(hex(c2))
    for c2, kind, target in RELOCS:
        o = at(c2)
        if kind == 'abs':
            struct.pack_into('>I', out, o + 2, target)
            continue
        op = out[o]
        assert op & 0xf0 == 0x60 and out[o + 1] == 0, 'expected bcc.w at %x' % c2
        if kind == 'bra':
            out[o] = 0x60
        disp = target - (C2_BASE + o + 2)
        assert -0x8000 <= disp < 0x8000
        struct.pack_into('>h', out, o + 2, disp)
    return bytes(out)


def md_checksum(rom):
    return sum(struct.unpack('>%dH' % ((len(rom) - 0x200) // 2), rom[0x200:])) & 0xffff


def build(md, prog, src=os.path.join(HERE, 'src', 'link.s')):
    rom = bytearray(md)
    code, syms = assemble(src)
    assert len(code) <= C2_BASE - BASE, 'link code overlaps the arcade blocks'
    blocks = c2_blocks(prog)
    end = C2_BASE + len(blocks)
    assert len(rom) >= end and all(b == 0xff for b in rom[BASE:end]), 'target area not free'
    rom[BASE:BASE + len(code)] = code
    rom[C2_BASE:end] = blocks
    for addr, old, new in hooks():
        assert rom[addr:addr + len(old)] == old, 'unexpected bytes at %x' % addr
        rom[addr:addr + len(new)] = new
    struct.pack_into('>H', rom, 0x18e, md_checksum(rom))
    return bytes(rom), syms


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--md', default=MD_ROM)
    ap.add_argument('--arcade', default=ARCADE_ZIP)
    ap.add_argument('-o', '--out', default=os.path.join(HERE, 'out', 'puyo2_link.md'))
    a = ap.parse_args()
    rom, _ = build(open(a.md, 'rb').read(), arcade_program(a.arcade))
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    open(a.out, 'wb').write(rom)
    print('wrote', a.out)


if __name__ == '__main__':
    main()
