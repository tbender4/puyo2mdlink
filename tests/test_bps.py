#!/usr/bin/env python3
"""tools/bps.py round trips, then (with the ROMs) that the release patch's literal bytes past
the link code hold no 8-byte run of the arcade program: the copied C2 code must arrive by
SourceCopy. usage: test_bps.py [--md ROM] [--arcade puyopuy2.zip]"""
import io, os, random, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import build
sys.path.insert(0, os.path.join(build.HERE, 'tools'))
import bps


def roundtrip(src, dst, copies={}):
    patch = bps.encode(src, dst, copies)
    out = io.BytesIO()
    bps.apply(src, patch, out)
    assert out.getvalue() == dst
    return patch


def literals(patch):
    """[(target offset, bytes)] of the TargetRead actions"""
    _, i = bps._read_varint(patch, 4)
    _, i = bps._read_varint(patch, i)
    meta, i = bps._read_varint(patch, i)
    i += meta
    pos, out = 0, []
    while i < len(patch) - 12:
        cmd, i = bps._read_varint(patch, i)
        kind, n = cmd & 3, (cmd >> 2) + 1
        if kind == 1:
            out.append((pos, patch[i:i + n]))
            i += n
        elif kind == 2:
            _, i = bps._read_varint(patch, i)
        pos += n
    return out


def synthetic():
    rnd = random.Random(1)
    src = bytes(rnd.randrange(256) for _ in range(5000))
    dst = bytearray(src[:3000])                       # target shorter than source
    dst[100:110] = b'0123456789'                      # TargetRead
    copies = {}
    for t, s in [(500, 4000), (501, 4001), (502, 4002), (700, 4500), (701, 10), (900, 2999)]:
        dst[t] = src[s]                               # forward and backward SourceCopy, split runs
        copies[t] = s
    patch = roundtrip(src, bytes(dst), copies)
    assert not any(o <= t < o + len(b) for t in copies for o, b in literals(patch)), 'copied byte in a TargetRead'
    roundtrip(src, src)                               # nothing changed
    roundtrip(src, src + b'tail')                     # target longer
    print('ok: synthetic BPS round trips')


def release():
    md_path = sys.argv[sys.argv.index('--md') + 1] if '--md' in sys.argv else build.MD_ROM
    arc = sys.argv[sys.argv.index('--arcade') + 1] if '--arcade' in sys.argv else build.ARCADE_ZIP
    if not (os.path.exists(md_path) and os.path.exists(arc)):
        print('skipped: release patch check (ROMs not found)')
        return
    md, prog = open(md_path, 'rb').read(), build.arcade_program(arc)
    rom, _ = build.build(md, prog)
    patch = build.bps_patch(md, prog, rom)          # asserts its own round trip
    grams = {bytes(prog[j:j + 8]) for lo, hi, _, _ in build.layout() for j in range(lo, hi - 7)}
    leak = [hex(o + j) for o, b in literals(patch) for j in range(len(b) - 7)
            if o + j + 8 > build.C2_BASE and b[j:j + 8] in grams]
    assert not leak, 'arcade bytes as TargetRead at %s' % leak[:10]
    print('ok: release patch %d bytes, copied C2 code by SourceCopy only' % len(patch))


if __name__ == '__main__':
    synthetic()
    release()
