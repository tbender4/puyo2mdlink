#!/usr/bin/env python3
"""Dev tool: map arcade (C2) code addresses to their Mega Drive equivalents.

Aligns the two programs instruction by instruction (difflib over capstone
output, ROM addresses masked; cached in out/align.pkl). Needs capstone.

usage: c2map.py --write              regenerate c2data.py from build.BLOCKS / build.GAPS
       c2map.py --splice LO-HI ...   plan splices of C2 gaps, with warnings
       c2map.py --votes ADDR ...     MD targets at the aligned call sites of a C2 routine
       c2map.py LO-HI ...            references leaving C2 blocks and their MD twins
"""
import difflib, functools, os, pickle, re, sys
import capstone

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import build

CS = capstone.Cs(capstone.CS_ARCH_M68K, capstone.CS_MODE_M68K_000)
CACHE = os.path.join(build.HERE, 'out', 'align.pkl')
PCREL = re.compile(r'b(ra|sr|hi|ls|cc|cs|ne|eq|vc|vs|pl|mi|ge|lt|gt|le)|db\w+')


def lin(b, lo, hi):
    """Linear disassembly; undecodable words become dc.w."""
    pc, out = lo, []
    while pc < hi:
        for i in CS.disasm(bytes(b[pc:hi]), pc):
            out.append((i.address, i.size, i.mnemonic, i.op_str))
            pc = i.address + i.size
        if pc < hi:
            out.append((pc, 2, 'dc.w', '')); pc += 2
    return out


def norm(m, o):
    def r(x):
        v = int(x.group(1), 16)
        if x.group(2) == '.l' and v >= 0x800000:
            return x.group(0)                       # RAM / IO stay
        if x.group(2) == '.l' or m.split('.')[0] in ('jsr', 'jmp', 'lea', 'pea') or PCREL.fullmatch(m.split('.')[0]):
            return 'A'
        return x.group(0)
    return m + ' ' + re.sub(r'\$([0-9a-f]+)(\.[lw])?', r, o)


def alignment():
    if os.path.exists(CACHE):
        return pickle.load(open(CACHE, 'rb'))
    c2 = build.arcade_program(build.ARCADE_ZIP)
    md = open(build.MD_ROM, 'rb').read()
    a, b = lin(c2, 0x200, 0x30000), lin(md, 0x200, 0x30000)
    sm = difflib.SequenceMatcher(None, [norm(x[2], x[3]) for x in a], [norm(x[2], x[3]) for x in b], autojunk=False)
    amap = {}
    for i, j, n in sm.get_matching_blocks():
        for k in range(n):
            amap[a[i + k][0]] = b[j + k][0]
    os.makedirs(os.path.dirname(CACHE), exist_ok=True)
    pickle.dump(amap, open(CACHE, 'wb'))
    return amap


def refs(prog, blocks):
    """(instruction address, mnemonic, target, absolute?) for each reference leaving its block."""
    out = []
    for lo, hi in blocks:
        for a, s, m, o in lin(prog, lo, hi):
            x = re.search(r'\$([0-9a-f]+)(\.l)?', o)
            if x and '(pc' in o and not lo <= int(x.group(1), 16) < hi and (
                    '(pc,' in o.replace(' ', '') or m.split('.')[0] not in ('lea', 'pea', 'jmp', 'jsr')):
                raise SystemExit('%06x %s %s: pc-relative data outside its range' % (a, m, o))
            if not x or int(x.group(1), 16) >= 0x100000 or '(pc' in o and m.split('.')[0] not in ('lea', 'pea', 'jmp', 'jsr'):
                continue
            t, op = int(x.group(1), 16), m.split('.')[0]
            absolute = bool(x.group(2)) and op in ('jsr', 'jmp', 'lea', 'pea')
            pcrel = bool(PCREL.fullmatch(op)) or '(pc' in o
            if absolute or (pcrel and not lo <= t < hi):
                out.append((a, m, t, absolute))
    return out


def same_code(prog, md, c2a, mda, n=3):
    """First n instructions match once ROM addresses are masked."""
    x = [norm(i[2], i[3]) for i in lin(prog, c2a, c2a + 24)][:n]
    y = [norm(i[2], i[3]) for i in lin(md, mda, mda + 24)][:n]
    return x == y


def site_votes(prog, md, amap, target):
    """MD targets called at the aligned twins of C2's call sites of target."""
    votes = {}
    mdi = {i[0]: i for i in lin(md, 0x200, 0x30000)}
    for a, s, m, o in lin(prog, 0x200, 0x30000):
        x = re.search(r'\$([0-9a-f]+)', o)
        if m.split('.')[0] in ('jsr', 'bsr', 'jmp') and x and int(x.group(1), 16) == target and a in amap:
            mi = mdi.get(amap[a])
            y = mi and re.search(r'\$([0-9a-f]+)', mi[3])
            if y and mi[2].split('.')[0] in ('jsr', 'bsr', 'jmp'):
                t = int(y.group(1), 16)
                votes[t] = votes.get(t, 0) + 1
    return votes


@functools.lru_cache(maxsize=None)
def md_branch_targets(md):
    t = {}
    for a, s, m, o in lin(md, 0x200, 0x30000):
        x = re.search(r'\$([0-9a-f]+)', o)
        if x and (PCREL.fullmatch(m.split('.')[0]) or m.split('.')[0] in ('jsr', 'jmp', 'lea', 'pea')):
            t.setdefault(int(x.group(1), 16), []).append(a)
    return t


def short_target(m, o):
    op, size = (m.split('.') + [''])[:2]
    x = re.search(r'\$([0-9a-f]+)', o)
    if x and size in ('b', 's') and PCREL.fullmatch(op):
        return int(x.group(1), 16)
    return None


def lin_addrs(prog, lo, hi):
    return [i[0] for i in lin(prog, lo, hi)]


def kind_of(a, m, o, absolute):
    op = m.split('.')[0]
    if absolute:
        return 'abs'
    if '(pc' in o:
        return 'pc16'
    assert m.endswith('.w'), '%06x %s: short branch leaves its block' % (a, m)
    return 'bra' if op == 'bra' else 'bsr' if op == 'bsr' else 'bcc'


def write_data(path):
    """Generate c2data.py: splice plan and relocations for build.BLOCKS and build.GAPS."""
    prog, md, amap = build.arcade_program(build.ARCADE_ZIP), open(build.MD_ROM, 'rb').read(), alignment()
    splices = []
    for g0, g1 in build.GAPS:
        lo, hi, at, ret, warn = splice(prog, md, amap, g0, g1)
        fatal = [w for w in warn if 'branch' in w and at < int(w.split()[5], 16) < at + 6]
        assert not fatal, fatal
        splices.append((lo, hi, at, ret, md[at:at + 6].hex()))
    ranges = list(build.BLOCKS) + [(lo, hi) for lo, hi, _, _, _ in splices]
    for lo, hi in ranges:                  # arcade and MD pads use different bits
        for a, sz, m, o in lin(prog, lo, hi):
            if re.search(r'\$fff07[0-7]', o) and a not in build.PAD_OK:
                raise SystemExit('%06x %s %s: joypad read, check bits and list in build.PAD_OK' % (a, m, o))
    out = ['# Generated by tools/c2map.py --write from build.BLOCKS and build.GAPS. Addresses only.',
           '# SPLICES: (C2 lo, C2 hi, MD patch address, MD return address, MD bytes replaced by the jmp)',
           'SPLICES = [']
    out += ['    (0x%x, 0x%x, 0x%x, 0x%x, %r),' % sp for sp in splices]
    out += [']', '', '# RELOCS: (C2 instruction, kind, target); target = MD address or (\'c2\', C2 address)', 'RELOCS = [']
    unresolved = []
    mdi = {i[0]: i for i in lin(md, 0x200, 0x30000)}
    def fmt(tgt):
        return "('c2', 0x%x)" % tgt[1] if isinstance(tgt, tuple) else '0x%x' % tgt if isinstance(tgt, int) else repr(tgt)
    for lo, hi in ranges:
        for a, m, t, absolute in refs(prog, [(lo, hi)]):
            if a in build.RELOC_FIX:
                k, tgt = build.RELOC_FIX[a]
                out.append('    (0x%x, %r, %s),  # fixed by hand' % (a, k, fmt(tgt)))
                continue
            if t in build.TARGET_FIX:
                tgt = build.TARGET_FIX[t]
            elif any(l <= t < h for l, h in ranges):
                tgt = ('c2', t)
            elif t in amap and same_code(prog, md, t, amap[t]):
                tgt = amap[t]
            else:
                unresolved.append('%06x %s -> %06x' % (a, m, t)); continue
            twin = mdi.get(amap.get(a))
            top = twin and twin[2].split('.')[0]
            x = top and (PCREL.fullmatch(top) or top in ('jsr', 'jmp', 'lea', 'pea')) and re.search(r'\$([0-9a-f]+)', twin[3])
            if isinstance(tgt, int) and x and int(x.group(1), 16) != tgt:   # the MD changed this branch: pick by hand
                unresolved.append('%06x %s -> %06x, but its MD twin %06x goes to %s' % (a, m, tgt, amap[a], x.group(1))); continue
            o = next(i[3] for i in lin(prog, a, a + 10) if i[0] == a)
            out.append('    (0x%x, %r, %s),  # C2 target $%x' % (a, kind_of(a, m, o, absolute), fmt(tgt), t))
    out.append(']')
    if unresolved:
        raise SystemExit('unresolved:\n  ' + '\n  '.join(unresolved))
    open(path, 'w').write('\n'.join(out) + '\n')


def splice(prog, md, amap, g0, g1):
    """Plan a splice of C2 [g0, g1): returns (lo, hi, md_at, md_ret, warnings)."""
    c2i = [i[0] for i in lin(prog, g0 - 0x80, g1 + 0x20)]
    g1 = min(a for a in c2i if a >= g1 and a in amap)
    ret = amap[g1]                         # MD twin of the first aligned instruction after the gap
    # MD bytes replaced by the gap: from the end of the last aligned instruction before it
    k = max(a for a in c2i if a < g0 and a in amap)
    nxt = min(a for a in c2i if a > k)
    md_at = amap[k] + (nxt - k)
    lo = nxt                               # C2 code from here on stands for the replaced MD bytes
    targets = md_branch_targets(md)
    def blocked(at):                       # an MD branch lands inside the jmp we would write
        return any(at < t < at + 6 for t in targets)
    if ret - md_at < 6:                    # need room for a jmp: take aligned instructions after
        g1f = g1
        while amap[g1f] - md_at < 6:
            g1f = min(a for a in lin_addrs(prog, g1f + 2, g1f + 0x40) if a in amap)
        pcrel_taken = any('(pc' in i[3] for i in lin(prog, g1, g1f))
        if not blocked(md_at) and not pcrel_taken:
            g1, ret = g1f, amap[g1f]
        else:                              # or before
            while ret - md_at < 6 or blocked(md_at):
                k = max(a for a in c2i if a < lo and a in amap)
                lo, md_at = k, amap[k]
    while True:                            # short branches must stay inside: grow the end
        far = [t for a, sz, m, o in lin(prog, lo, g1) for t in [short_target(m, o)]
               if t is not None and not lo <= t < g1]
        if not far:
            break
        if min(far) < lo:                  # grow the start back to the target
            assert min(far) in amap, 'short branch to unaligned %x' % min(far)
            lo = min(far); md_at = amap[lo]
        if max(far) >= g1:
            g1 = min(a for a in lin_addrs(prog, g1, max(far) + 0x40) if a > max(far) and a in amap)
            ret = amap[g1]
    warn = []
    for t, srcs in targets.items():
        srcs = [x for x in srcs if not md_at <= x < ret]   # MD's own replacement code goes away
        if srcs and (md_at < t < md_at + 6 or (md_at < t < ret and t not in [amap.get(a) for a in c2i])):
            warn.append('MD branch into replaced bytes: %06x from %s' % (t, ' '.join('%06x' % s for s in srcs)))
    starts = {i[0] for i in lin(md, md_at, ret)}
    for i in range(0x200, 0x40000, 2):     # code addresses stored as data (jump tables)
        v = int.from_bytes(md[i:i + 4], 'big')
        if md_at < v < ret and v in starts:
            warn.append('MD long %06x at %06x points into replaced bytes' % (v, i))
    return lo, g1, md_at, ret, warn


def main():
    if sys.argv[1] == '--write':
        write_data(os.path.join(build.HERE, 'c2data.py'))
        return
    if sys.argv[1] == '--splice':
        prog, md, amap = build.arcade_program(build.ARCADE_ZIP), open(build.MD_ROM, 'rb').read(), alignment()
        for arg in sys.argv[2:]:
            g0, g1 = (int(x, 16) for x in arg.split('-'))
            lo, hi, at, ret, warn = splice(prog, md, amap, g0, g1)
            print('C2 %06x-%06x -> patch MD %06x (%d bytes replaced), return %06x %s' % (
                lo, hi, at, ret - at, ret, '; '.join(warn)))
        return
    if sys.argv[1] == '--votes':
        prog, md, amap = build.arcade_program(build.ARCADE_ZIP), open(build.MD_ROM, 'rb').read(), alignment()
        for t in sys.argv[2:]:
            print(t, {'%x' % k: v for k, v in site_votes(prog, md, amap, int(t, 16)).items()})
        return
    blocks = [tuple(int(x, 16) for x in arg.split('-')) for arg in sys.argv[1:]]
    prog = build.arcade_program(build.ARCADE_ZIP)
    md = open(build.MD_ROM, 'rb').read()
    amap = alignment()
    for a, m, t, absolute in refs(prog, blocks):
        inside = next(('block %x' % lo for lo, hi in blocks if lo <= t < hi), None)
        mt = amap.get(t)
        if inside:
            note = inside
        elif mt:
            note = 'md %06x%s' % (mt, '' if same_code(prog, md, t, mt) else '  CHECK: code differs')
        else:
            note = 'UNRESOLVED'
        print('%06x %-7s -> %06x  %s' % (a, m, t, note))


if __name__ == '__main__':
    main()
