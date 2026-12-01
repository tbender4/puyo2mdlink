#!/usr/bin/env python3
"""Rechecks build.RELOCS: disassembles the copied arcade blocks and asserts
that every branch, call or code address leaving them is relocated.
Needs: pip install capstone. usage: test_build.py [--arcade puyopuy2.zip]"""
import os, re, sys
import capstone

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import build

# references left as they are, with the reason
UNREACHABLE = {0x183c0}   # lea $1a788 (link-down screen): build makes the beq before it a bra


def main():
    arc = sys.argv[sys.argv.index('--arcade') + 1] if '--arcade' in sys.argv else build.ARCADE_ZIP
    prog = build.arcade_program(arc)
    cs = capstone.Cs(capstone.CS_ARCH_M68K, capstone.CS_MODE_M68K_000)
    blocks = (build.PARSER, build.STATUS)
    found = set()
    for lo, hi in blocks:
        pc = lo
        for i in cs.disasm(bytes(prog[lo:hi]), lo):
            pc = i.address + i.size
            m = re.search(r'\$([0-9a-f]+)(\.l)?', i.op_str)
            if not m or int(m.group(1), 16) >= 0x100000:
                continue
            op = i.mnemonic.split('.')[0]
            pcrel = re.fullmatch(r'b(ra|sr|hi|ls|cc|cs|ne|eq|vc|vs|pl|mi|ge|lt|gt|le)|db\w+', op)
            absolute = m.group(2) and op in ('jsr', 'jmp', 'lea', 'pea')
            # absolute code addresses always move; pc-relative ones only leaving their block
            if absolute or (pcrel and not lo <= int(m.group(1), 16) < hi):
                found.add(i.address)
        assert pc == hi, 'disassembly stopped at %x' % pc
    want = {a for a, _, _ in build.RELOCS} | UNREACHABLE
    assert found == want, 'unrelocated %s, stale %s' % (
        sorted(map(hex, found - want)), sorted(map(hex, want - found)))
    print('ok: %d external references, all accounted for' % len(found))


if __name__ == '__main__':
    main()
