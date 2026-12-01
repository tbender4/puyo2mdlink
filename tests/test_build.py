#!/usr/bin/env python3
"""Rechecks build.RELOCS: disassembles the copied arcade blocks and asserts
that every branch, call or code address leaving them is relocated.
Needs: pip install capstone. usage: test_build.py [--arcade puyopuy2.zip]"""
import os, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import build
sys.path.insert(0, os.path.join(build.HERE, 'tools'))
import c2map


def main():
    arc = sys.argv[sys.argv.index('--arcade') + 1] if '--arcade' in sys.argv else build.ARCADE_ZIP
    prog = build.arcade_program(arc)
    ranges = list(build.BLOCKS) + [(lo, hi) for lo, hi, _, _, _ in build.SPLICES]
    found = {a for lo, hi in ranges for a, _, _, _ in c2map.refs(prog, [(lo, hi)])}
    want = {a for a, kind, _ in build.RELOCS}
    assert found == want, 'unrelocated %s, stale %s' % (
        sorted(map(hex, found - want)), sorted(map(hex, want - found)))
    print('ok: %d external references, all accounted for' % len(found))


if __name__ == '__main__':
    main()
