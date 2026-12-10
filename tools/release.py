#!/usr/bin/env python3
"""tools/release.py - Publish a directory of release files to a GitHub Release.

Trimmed from puyopuy2e's tools/release.py (its version numbering, commit cf10596): the patch is
published as puyo2mdlink-vX.Y.bps, starting at v1.0 (RC releases before it count as none), and
Y goes up by one only when the patch differs from the previous release's. Only the Python 3
standard library is used. Reads GITHUB_TOKEN from the environment."""
import argparse, json, os, re, subprocess, sys, urllib.error, urllib.parse, urllib.request
from pathlib import Path

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
import build

API_BASE = 'https://api.github.com'
UPLOAD_BASE = 'https://uploads.github.com'
HTTP_TIMEOUT = 60
PATCH = 'puyo2mdlink.bps'
PATCH_NAME = re.compile(r'puyo2mdlink-(?:rc\d+|v(\d+)\.(\d+))\.bps')   # rcN: releases before v1.0


def number_version(dist, prev):
    """Rename dist's puyo2mdlink.bps to puyo2mdlink-vX.Y.bps. prev is the previous release's
    {asset name: bytes}; one without a vX.Y patch (an RC release, or none) makes this v1.0.
    Returns 'vX.Y'."""
    old = {(int(m[1]), int(m[2])): data for name, data in prev.items()
           if (m := PATCH_NAME.fullmatch(name)) and m[1]}
    f = Path(dist) / PATCH
    if old:
        major, minor = max(old)
        minor += old[major, minor] != f.read_bytes()
    else:
        major, minor = 1, 0
    ver = f'v{major}.{minor}'
    f.rename(f.with_name(f'puyo2mdlink-{ver}.bps'))
    return ver


def new_files(dist, prev):
    """dist's files that the previous release lacks or has with other bytes (a patcher script
    fix is published even when the version does not move)"""
    return [f.name for f in sorted(Path(dist).iterdir()) if prev.get(f.name) != f.read_bytes()]


def previous_assets(repo, tag, token):
    """{name: bytes} of the newest published release older than tag that has its patch (the
    patch is uploaded last, so only a complete release has it); {} if none"""
    releases = [r for r in _gh_request('GET', f'{API_BASE}/repos/{repo}/releases?per_page=30', token)
                if not r.get('draft')]      # newest first; a re-run of an older tag skips the newer ones
    start = next((i + 1 for i, r in enumerate(releases) if r.get('tag_name') == tag), 0)
    rel = next((r for r in releases[start:] if any(PATCH_NAME.fullmatch(a['name']) for a in r.get('assets', ()))), None)
    out = {}
    for a in (rel or {}).get('assets', ()):
        with urllib.request.urlopen(a['browser_download_url'], timeout=HTTP_TIMEOUT) as resp:
            out[a['name']] = resp.read()
    return out


def _git(cwd, *args):
    r = subprocess.run(['git', '-C', cwd, *args], capture_output=True, text=True, encoding='utf-8', errors='replace')
    return r.stdout.strip() if r.returncode == 0 else ''


def git_changelog(cwd=ROOT):
    """Return (prev_tag, [subject, ...]) since the previous git tag; no commits for the first release."""
    prev_tag = _git(cwd, 'describe', '--tags', '--abbrev=0', 'HEAD^')
    if not prev_tag:
        return '', []
    raw = _git(cwd, 'log', '--no-merges', '--format=%s', f'{prev_tag}..HEAD')
    return prev_tag, [line for line in raw.splitlines() if line]


def release_notes(repo=None, tag=None, prev_tag='', commits=(), patch=PATCH):
    """GitHub Release markdown: git commits, the ROMs needed, how to patch."""
    md = os.path.basename(build.MD_ROM)
    lines = []
    if commits:
        lines.append('### Changes')
        lines += [f'- {subj}' for subj in commits]
        if repo and prev_tag and tag:
            lines += ['', f'**Full Changelog:** https://github.com/{repo}/compare/{prev_tag}...{tag}']
        lines.append('')
    lines += [
        '### ROMs required',
        '',
        '| File | Size | CRC32 |',
        '|---|---|---|',
        f'| `{md}` | 2,097,152 | `{build.MD_CRC:08x}` |',
    ]
    lines += [f'| `{name}` in `puyopuy2.zip` | 524,288 | `{crc:08x}` |' for name, crc in build.CHIPS]
    lines += [
        '',
        '### Patching',
        f'Put `{patch}`, the script for your system and your two ROMs in one folder, then run:',
        '',
        '#### Windows (PowerShell)',
        '```powershell',
        rf'powershell -ExecutionPolicy Bypass -File .\patch.ps1 "{md}" puyopuy2.zip {patch}',
        '```',
        '',
        '#### Linux / macOS',
        '```sh',
        f'sh patch.sh "{md}" puyopuy2.zip {patch}',
        '```',
        '',
        'The output is `Puyo Puyo 2 (Japan) (v1.1) [4P Link].md` next to the Mega Drive ROM.',
        '',
        '### Manual patching',
        'The patch applies to `base.bin` (the Mega Drive ROM followed by the two arcade chips), not to '
        'the Mega Drive ROM. Write it with `--base-only` (`-BaseOnly` in PowerShell), then apply '
        f'`{patch}` with a BPS patcher such as [RomPatcher.js](https://www.marcrobledo.com/RomPatcher.js/).',
    ]
    return '\n'.join(lines)


def _gh_request(method, url, token, body=None, content_type='application/json'):
    headers = {
        'Authorization': f'Bearer {token}',
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
        'User-Agent': 'puyo2mdlink-release',
    }
    if body is not None:
        headers['Content-Type'] = content_type
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT) as resp:
        raw = resp.read()
        return json.loads(raw.decode('utf-8')) if raw else None


def _find_release(repo, tag, token):
    tag_q = urllib.parse.quote(tag, safe='')
    try:
        return _gh_request('GET', f'{API_BASE}/repos/{repo}/releases/tags/{tag_q}', token)
    except urllib.error.HTTPError as e:
        if e.code != 404:
            raise
        e.close()
    # Draft releases are hidden from /releases/tags/{tag}; check recent releases for a matching draft
    releases = _gh_request('GET', f'{API_BASE}/repos/{repo}/releases?per_page=30', token)
    return next((r for r in releases if r.get('tag_name') == tag), None)


def publish_github_release(repo, tag, files, token, title=None, body='', draft=False, target=None):
    """Create or update a GitHub Release for `tag` and idempotently upload `files`."""
    rel = _find_release(repo, tag, token)
    spec = {'tag_name': tag, 'name': title or tag, 'body': body, 'draft': draft}
    if not draft:
        spec['make_latest'] = 'true'
    if target:
        spec['target_commitish'] = target
    if rel is None:
        rel = _gh_request('POST', f'{API_BASE}/repos/{repo}/releases', token, json.dumps(spec).encode('utf-8'))
        print(f'created GitHub release {tag} (id={rel["id"]}, draft={draft})')
    else:
        rel = _gh_request('PATCH', f'{API_BASE}/repos/{repo}/releases/{rel["id"]}', token,
                          json.dumps(spec).encode('utf-8'))
        print(f'updated GitHub release {tag} (id={rel["id"]}, draft={rel.get("draft")})')

    existing = {a['name']: a['id'] for a in rel.get('assets', ())}
    # the patch goes first and comes back last: only a complete release has it (see previous_assets)
    for name in [n for n in existing if PATCH_NAME.fullmatch(n)]:
        _gh_request('DELETE', f'{API_BASE}/repos/{repo}/releases/assets/{existing.pop(name)}', token)
    for path in sorted(files, key=lambda f: bool(PATCH_NAME.fullmatch(os.path.basename(f)))):
        name = os.path.basename(path)
        if name in existing:
            _gh_request('DELETE', f'{API_BASE}/repos/{repo}/releases/assets/{existing[name]}', token)
        data = Path(path).read_bytes()
        ctype = 'text/plain' if name.endswith(('.ps1', '.sh')) else 'application/octet-stream'
        url = f'{UPLOAD_BASE}/repos/{repo}/releases/{rel["id"]}/assets?name={urllib.parse.quote(name)}'
        _gh_request('POST', url, token, body=data, content_type=ctype)
        print(f'uploaded {name} ({len(data)} bytes)')
    return rel.get('html_url', '')


def main():
    p = argparse.ArgumentParser(description='Publish release files to a GitHub Release.')
    p.add_argument('--dir', default=os.path.join(ROOT, 'dist'), help='directory of files to upload (default: dist)')
    p.add_argument('--tag', required=True, help='GitHub Release tag name')
    p.add_argument('--repo', required=True, help='GitHub repository OWNER/REPO')
    p.add_argument('--target', help='branch or commit SHA for GitHub release tag (default: repo default branch)')
    p.add_argument('--draft', action='store_true', help='create GitHub release as draft')
    args = p.parse_args()

    token = os.environ.get('GITHUB_TOKEN')
    if not token:
        raise SystemExit('GITHUB_TOKEN environment variable is required')
    if not (Path(args.dir) / PATCH).is_file():
        raise SystemExit(f'{PATCH} not found in {args.dir}')

    prev_tag, commits = git_changelog(ROOT)
    try:
        prev = previous_assets(args.repo, args.tag, token)
        ver = number_version(args.dir, prev)
        if not new_files(args.dir, prev):
            print('nothing differs from the previous release: nothing to publish')
            return
        files = sorted(str(f) for f in Path(args.dir).iterdir() if f.is_file())
        title = f'puyo2mdlink {ver}'
        url = publish_github_release(
            args.repo, args.tag, files, token, title=title,
            body=release_notes(repo=args.repo, tag=args.tag, prev_tag=prev_tag, commits=commits,
                               patch=f'puyo2mdlink-{ver}.bps'),
            draft=args.draft, target=args.target,
        )
    except urllib.error.HTTPError as e:
        raise SystemExit(f'GitHub API error {e.code}: {e.read().decode("utf-8", "replace")}')
    except (urllib.error.URLError, TimeoutError) as e:
        raise SystemExit(f'GitHub request failed: {e}')
    print('release URL:', url)
    if os.environ.get('GITHUB_OUTPUT'):     # step outputs for later workflow steps
        with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as f:
            f.write(f'url={url}\ntitle={title}\n')


if __name__ == '__main__':
    main()
