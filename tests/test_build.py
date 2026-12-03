#!/usr/bin/env python3
"""Rechecks build.RELOCS: disassembles the copied arcade blocks and asserts
that every branch, call or code address leaving them is relocated and
that nothing undecodable sits outside build.DATA. With m68k binutils, also
that src/link.bin and src/link_syms.json match src/link.s (build.py --assemble).
Needs: pip install capstone. usage: test_build.py [--arcade puyopuy2.zip]"""
import json, os, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import build, build_c2
sys.path.insert(0, os.path.join(build.HERE, 'tools'))
import c2map


def main():
    arc = sys.argv[sys.argv.index('--arcade') + 1] if '--arcade' in sys.argv else build.ARCADE_ZIP
    prog = build.arcade_program(arc)
    ranges = list(build.BLOCKS) + [(lo, hi) for lo, hi, _, _, _ in build.SPLICES]
    found = {a for a, _, _, _ in c2map.refs(prog, ranges)}
    want = {a for a, _, _ in build.RELOCS}
    assert found == want, 'unrelocated %s, stale %s' % (
        sorted(map(hex, found - want)), sorted(map(hex, want - found)))
    bad = [hex(pc) for lo, hi in ranges for pc, _, m, _ in c2map.lin(prog, lo, hi)
           if m == 'dc.w' and not any(a <= pc < b for a, b in build.DATA)]
    assert not bad, 'undecodable words outside build.DATA: %s' % bad
    print('ok: %d external references, all accounted for' % len(found))
    build_c2.build_c2(prog)       # C2 hooks match the stock program, nothing protected moved
    print('ok: C2 build applies')
    try:
        code, syms = build.assemble()
    except SystemExit as e:
        if 'not found' not in str(e):
            raise
        print('skipped: link.bin check (%s)' % e)
        return
    assert code == open(build.LINK_BIN, 'rb').read() and syms == json.load(open(build.LINK_SYMS)),         'src/link.bin is stale: run build.py --assemble'
    print('ok: link.bin matches link.s')
    code, syms = build_c2.assemble()
    assert code == open(build_c2.C2_BIN, 'rb').read() and syms == json.load(open(build_c2.C2_SYMS)), \
        'src/c2link.bin is stale: run build_c2.py --assemble'
    print('ok: c2link.bin matches c2link.s')


if __name__ == '__main__':
    main()
