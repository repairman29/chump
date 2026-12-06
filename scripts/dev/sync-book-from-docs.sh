#!/usr/bin/env bash
# Copy canonical docs/ markdown into book/src/ for mdBook (local serve; Pages is MkDocs now).
# dissertation.md and architecture.md stay authoritative in book/src/ — never overwritten here.
#
# Relative links in the copied chapters are written for their docs/ location and
# break once the file sits in book/src/ (ZERO-WASTE-159). After each copy the
# links are rewritten: a target that is itself a synced chapter becomes a chapter
# link, any other existing repo file becomes a GitHub blob URL, and a target that
# does not exist is left untouched so scripts/ci/test-markdown-intra-doc-links.sh
# still flags it. Running the script twice is a no-op (idempotent).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
[ -d book/src ] || exit 0
if ! command -v python3 >/dev/null 2>&1; then
    echo "sync-book-from-docs.sh: python3 is required for the link rewrite step (none on PATH); book/src NOT updated" >&2
    exit 2
fi

# source path → chapter file (book/src/<chapter>)
PAIRS="
docs/briefs/CHUMP_PROJECT_BRIEF.md project-brief.md
docs/process/EXTERNAL_GOLDEN_PATH.md getting-started.md
docs/operations/OPERATIONS.md operations.md
docs/architecture/RUST_INFRASTRUCTURE.md rust-infrastructure.md
docs/operations/METRICS.md metrics.md
docs/strategy/CHUMP_TO_CHAMP.md chump-to-champ.md
docs/ROADMAP.md roadmap.md
docs/research/consciousness-framework-paper.md research-paper.md
docs/research/RESEARCH_COMMUNITY.md research-community.md
docs/process/RESEARCH_INTEGRITY.md research-integrity.md
docs/operations/OOPS.md oops.md
"

while read -r src chapter; do
    [ -n "$src" ] || continue
    cp "$src" "book/src/$chapter"
done <<< "$PAIRS"

export PAIRS
python3 - <<'PY'
import os, re, sys
pairs = [l.split() for l in os.environ["PAIRS"].splitlines() if l.strip()]
chapter_of = {src: ch for src, ch in pairs}
BLOB = "https://github.com/repairman29/chump/blob/main/"
link_re = re.compile(r'(\]\()([^)\s]+)(\))')

def rewrite(src, chapter):
    srcdir = os.path.dirname(src)
    path = os.path.join("book/src", chapter)
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    def sub(m):
        target = m.group(2)
        if re.match(r'^[a-zA-Z][a-zA-Z0-9+.-]*:', target) or target.startswith('#'):
            return m.group(0)
        base, anchor = (target.split('#', 1) + [''])[:2]
        anchor = ('#' + anchor) if anchor else ''
        resolved = os.path.normpath(os.path.join(srcdir, base))
        if resolved in chapter_of:
            return f"{m.group(1)}{chapter_of[resolved]}{anchor}{m.group(3)}"
        if os.path.exists(resolved) and not resolved.startswith('..'):
            return f"{m.group(1)}{BLOB}{resolved}{anchor}{m.group(3)}"
        return m.group(0)
    new = link_re.sub(sub, text)
    if new != text:
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(new)

for src, chapter in pairs:
    rewrite(src, chapter)
PY
