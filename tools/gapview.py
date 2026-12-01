#!/usr/bin/env python3
"""Dev tool: C2 gap code next to the MD code it replaces (c2data.SPLICES). usage: gapview.py C2LO [...]"""
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build, c2map
prog, md = build.arcade_program(build.ARCADE_ZIP), open(build.MD_ROM, 'rb').read()
for arg in sys.argv[1:]:
    lo = int(arg, 16)
    for l, h, at, ret, _ in build.SPLICES:
        if l == lo:
            a = ['%05x %s %s' % (x[0], x[2], x[3]) for x in c2map.lin(prog, l, h)]
            b = ['%05x %s %s' % (x[0], x[2], x[3]) for x in c2map.lin(md, at, ret)]
            print('== C2 %x-%x | MD %x-%x' % (l, h, at, ret))
            for i in range(max(len(a), len(b))):
                print('%-52s| %s' % (a[i][:52] if i < len(a) else '', b[i][:52] if i < len(b) else ''))
