#!/usr/bin/env bash
# test-no-404-callers-pwa.sh — INFRA-1470
# Every fetch('/api/...') / EventSource('/api/...') path literal in web/v2/*.js
# must match a route registered via .route("...") in src/web_server.rs or
# src/routes/. Prevents silent-404 PWA console errors.
set -euo pipefail
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$ROOT"
python3 -I - <<'PY'
import re, glob, sys
routes = set()
files = ["src/web_server.rs"] + glob.glob("src/routes/**/*.rs", recursive=True)
for f in files:
    txt = open(f, encoding="utf-8", errors="replace").read()
    for m in re.finditer(r'\.route\(\s*"(/api[^"]*)"', txt):
        routes.add(m.group(1))
pats = []
for r in routes:
    p = re.escape(r)
    p = re.sub(r'\\\{\\\*[^}]*\\\}|\\\{\*[^}]*\}', '.*', p)
    p = re.sub(r'\\\{[^}]*\\\}', '[^/]+', p)
    pats.append(re.compile('^' + p + '/?$'))
def seg_match(path, route):
    a, b = path.strip('/').split('/'), route.strip('/').split('/')
    if len(a) != len(b):
        return False
    return all(x == 'X' or y.startswith('{') or x == y for x, y in zip(a, b))
bad = []
for f in sorted(glob.glob("web/v2/*.js")):
    for n, line in enumerate(open(f, encoding="utf-8", errors="replace"), 1):
        for m in re.finditer(r'''['"`](/api/[^'"`?\s]*)''', line):
            path = m.group(1)
            if path == '/api/...':
                continue
            if path in ('/api', '/api/'):
                continue
            path = re.sub(r'\$\{[^}]*\}?', 'X', path)
            if path in ('/api', '/api/'):
                continue
            path = re.sub(r'([^/])X$', r'\1', path)  # trailing ${query} suffix
            if 'X' in path.split('/') and any(seg_match(path, r) for r in routes):
                continue
            if path.endswith('/') and '/X' not in path:
                path = path.rstrip('/')
            if path.endswith('/'):
                # prefix literal followed by concatenation; check as prefix
                if not any(p.pattern.startswith('^' + re.escape(path.rstrip('/'))) for p in pats):
                    bad.append((f, n, path))
                continue
            if not any(p.match(path) for p in pats):
                bad.append((f, n, path))
if bad:
    for f, n, p in bad:
        print(f"FAIL {f}:{n}: {p} has no route in src/web_server.rs / src/routes")
    sys.exit(1)
print(f"PASS: all web/v2 /api callers match one of {len(routes)} routes")
PY
