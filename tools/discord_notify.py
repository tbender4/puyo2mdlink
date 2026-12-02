#!/usr/bin/env python3
"""tools/discord_notify.py - Post one embed to the Discord webhook in $DISCORD_WEBHOOK_URL.

Usage (release workflow): discord_notify.py STATE TITLE [URL]
STATE picks the color: start, success, failure (anything else, e.g. cancelled, is grey).
The title gets the repository name in front; the description is the commit's first line
($TOPLINE) and a link to the run log, which is also the title link unless URL is given.
Does nothing when DISCORD_WEBHOOK_URL is empty. Only the Python 3 standard library is used."""
import json, os, sys, urllib.error, urllib.request

COLORS = {'start': 0x5865F2, 'success': 0x2ECC71, 'failure': 0xE74C3C}


def embed(state, title, url, env):
    repo = env['GITHUB_REPOSITORY']
    run = f"{env['GITHUB_SERVER_URL']}/{repo}/actions/runs/{env['GITHUB_RUN_ID']}"
    line = (env.get('TOPLINE') or 'Manual run').splitlines()[0]
    return {'title': f"{repo.split('/')[-1]}: {title}", 'url': url or run,
            'description': f'{line}\n[Run log]({run})', 'color': COLORS.get(state, 0x95A5A6)}


def main():
    hook = os.environ.get('DISCORD_WEBHOOK_URL', '')
    if not hook:
        return
    state, title, url = (sys.argv[1:] + [''])[:3]
    env = os.environ
    # wait=true: without it Discord answers 204 even when it drops the message
    req = urllib.request.Request(hook + ('&' if '?' in hook else '?') + 'wait=true',
                                 json.dumps({'embeds': [embed(state, title, url, env)]}).encode(),
                                 {'Content-Type': 'application/json',
                                  'User-Agent': f"DiscordBot ({env['GITHUB_SERVER_URL']}/{env['GITHUB_REPOSITORY']}, 1)"})
    try:
        urllib.request.urlopen(req, timeout=10)
    except urllib.error.HTTPError as e:
        raise SystemExit(f'Discord HTTP {e.code}: {e.read().decode("utf-8", "replace")}')


if __name__ == '__main__':
    main()
