#!/usr/bin/env bash
# Build the standalone MIT copy of repo-sentinel in a new directory. Publishes nothing.
#
#   tools/repo-sentinel/release/export.sh DEST     DEST must not exist yet
#
# The MIT text and manifest license exist only in the exported copy, so merging this
# directory does not grant anyone MIT rights. See RELEASE_CALL.md.
set -euo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="${1:?usage: export.sh DEST}"
[[ ! -e "$DEST" ]] || { echo "export: $DEST already exists" >&2; exit 2; }
mkdir -p "$DEST"

# Named files only: a stray local file must never reach the export.
for f in Cargo.toml Cargo.lock README.md src tests; do cp -R "$SRC/$f" "$DEST/"; done
printf 'target/\n.env*\n!.env.example\n*service*account*.json\n*.bak\n*.backup\n*.pem\n' >"$DEST/.gitignore"

python3 - "$DEST" <<'PY'
import pathlib, re, sys
dest = pathlib.Path(sys.argv[1])
def edit(name, old, new):
    text, n = re.subn(old, new, (dest / name).read_text(), flags=re.M)
    if n != 1:
        sys.exit(f"export: expected one match for {old!r} in {name}, found {n}")
    (dest / name).write_text(text)
edit("Cargo.toml", r'^(?:#.*\n)+license = .*\npublish = false\n', 'license = "MIT"\n')
edit("README.md", r"^AGPL-3\.0-only$", "MIT")
PY

cat >"$DEST/LICENSE" <<'TXT'
MIT License

Copyright (c) 2026 Jeff Adkins

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
TXT
echo "export: wrote $DEST"
