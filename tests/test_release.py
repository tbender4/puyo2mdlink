#!/usr/bin/env python3
"""Version numbering and previous-release lookup of tools/release.py (stdlib only, no network)."""
import contextlib, io, os, sys, tempfile, urllib.request
from pathlib import Path

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'tools'))
import release


def test_number_version():
    prev = [{'puyo2mdlink-rc7.bps': b'P', 'patch.sh': b'sh', 'patch.ps1': b'ps'}]   # the last RC release

    def publish(files):
        with tempfile.TemporaryDirectory() as td:
            for name, data in files.items():
                (Path(td) / name).write_bytes(data)
            ver = release.number_version(td, prev[0])
            new = release.new_files(td, prev[0])
            if new:
                prev[0] = {f.name: f.read_bytes() for f in Path(td).iterdir()}
            return ver, new

    build = {'puyo2mdlink.bps': b'P', 'patch.sh': b'sh', 'patch.ps1': b'ps'}
    assert publish(build) == ('v1.0', ['puyo2mdlink-v1.0.bps'])        # the RC promotes to v1.0
    assert publish(build) == ('v1.0', [])                              # nothing to publish
    assert publish(dict(build, **{'patch.sh': b'sh2'})) == ('v1.0', ['patch.sh'])  # script fix, same version
    assert publish(dict(build, **{'patch.sh': b'sh2', 'puyo2mdlink.bps': b'P2'})) == ('v1.1', ['puyo2mdlink-v1.1.bps'])
    prev[0] = {'puyo2mdlink-v1.9.bps': b'P9'}
    assert publish({'puyo2mdlink.bps': b'P10'}) == ('v1.10', ['puyo2mdlink-v1.10.bps'])   # not v2.0
    print('PASS version numbering')


def test_previous_assets():
    def rel(tag, rc=True, draft=False):
        names = ['patch.sh'] + (['puyo2mdlink-rc1.bps'] if rc else [])
        return {'tag_name': tag, 'draft': draft,
                'assets': [{'name': n, 'browser_download_url': f'https://dl/{tag}/{n}'} for n in names]}

    listed = [rel('r6', draft=True), rel('r5'), rel('r4', rc=False), rel('r3'), rel('r2')]
    orig_req, orig_open = release._gh_request, urllib.request.urlopen
    release._gh_request = lambda *a, **k: listed
    urllib.request.urlopen = lambda url, timeout=None: contextlib.closing(io.BytesIO(url.encode()))
    try:
        names = ('patch.sh', 'puyo2mdlink-rc1.bps')
        assert release.previous_assets('me/repo', 'r7', 'tok') == {n: f'https://dl/r5/{n}'.encode() for n in names}
        # re-run of r5: skips r4 (no patch: incomplete)
        assert release.previous_assets('me/repo', 'r5', 'tok') == {n: f'https://dl/r3/{n}'.encode() for n in names}
        assert release.previous_assets('me/repo', 'r2', 'tok') == {}
    finally:
        release._gh_request, urllib.request.urlopen = orig_req, orig_open
    print('PASS previous release lookup')


if __name__ == '__main__':
    test_number_version()
    test_previous_assets()
