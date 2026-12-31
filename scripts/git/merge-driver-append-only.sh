#!/usr/bin/env bash
# merge-driver-append-only.sh — INFRA-1389
#
# Generic pure-append merge driver for files where concurrent PRs exclusively
# add new entries at the end (never edit the shared prefix).
#
# Registered for:
#   Cargo.toml       — new [dependencies] / [[bin]] entries
#   web/v2/app.js    — new component class definitions + VIEWS entries
#   src/main.rs      — new route arms / handler registrations
#
# Algorithm (same as ci-yml-add-row but without YAML step-body validation):
#   1. Verify both ours and theirs start with ancestor verbatim (pure-append check).
#      Any insertion or edit in the shared prefix → decline: exit 1 with the
#      real 3-way merge (and its conflict markers) written to %A.
#   2. Extract theirs' tail beyond ancestor length.
#   3. Deduplicate: remove any theirs-tail lines that already appear in ours
#      (handles the case where both branches added the same dep/class).
#   4. Append deduplicated tail to ours.
#
# Deduplication is line-granular to handle Cargo.toml dependencies where two
# PRs independently add the exact same `serde = "1"` line.
#
# Callers: git merge / rebase when .gitattributes assigns `merge=<driver-name>`
# Arguments (git merge driver convention):
#   $1 = %O  ancestor temp file
#   $2 = %A  ours temp file  (driver modifies this in-place)
#   $3 = %B  theirs temp file
#   $4 = %L  conflict-marker length

set -euo pipefail

ANCESTOR="$1"
OURS="$2"
THEIRS="$3"
MARKER_SIZE="${4:-7}"
[[ "$MARKER_SIZE" =~ ^[0-9]+$ ]] || MARKER_SIZE=7

# refuse: decline the merge WITHOUT losing the incoming hunk.
# git does not fall back to its own 3-way merge when a custom driver exits
# non-zero: it marks the path conflicted and keeps whatever is in %A. Leaving %A
# untouched therefore shows "ours" with no markers, and the next `git add` +
# `--continue` silently drops theirs' hunk. Write the real 3-way result instead
# (conflict markers where the sides collide, both sides' text otherwise).
refuse() {
  local tmp rc=0
  tmp="$(mktemp "${TMPDIR:-/tmp}/merge-refuse.XXXXXX")" || exit 1
  git merge-file -p --marker-size="$MARKER_SIZE" -L ours -L base -L theirs \
    "$OURS" "$ANCESTOR" "$THEIRS" > "$tmp" 2>/dev/null || rc=$?
  # 0 = clean, 1..127 = conflict count, >=128 = merge-file itself failed.
  if [[ $rc -lt 128 ]]; then
    cat "$tmp" > "$OURS"
  else
    echo "[$(basename "$0")] WARNING: 3-way merge failed; the working copy holds OUR side only" >&2
  fi
  rm -f "$tmp"
  echo "[$(basename "$0")] declined to auto-merge; review both sides before 'git add'" >&2
  exit 1
}

if [[ ! -f "$ANCESTOR" ]] || [[ ! -f "$OURS" ]] || [[ ! -f "$THEIRS" ]]; then
  exit 1
fi

ancestor_lines=$(wc -l < "$ANCESTOR")
ours_lines=$(wc -l < "$OURS")
theirs_lines=$(wc -l < "$THEIRS")

# Both branches must only have grown (no deletions from the ancestor).
if [[ $ours_lines -lt $ancestor_lines ]] || [[ $theirs_lines -lt $ancestor_lines ]]; then
  refuse
fi

# Pure-append check: first ancestor_lines of ours and theirs must match ancestor.
if ! diff -q <(head -n "$ancestor_lines" "$OURS")   "$ANCESTOR" > /dev/null 2>&1; then
  refuse
fi
if ! diff -q <(head -n "$ancestor_lines" "$THEIRS") "$ANCESTOR" > /dev/null 2>&1; then
  refuse
fi

# Extract the lines theirs appended beyond the shared ancestor.
theirs_tail=$(tail -n +"$((ancestor_lines + 1))" "$THEIRS")

if [[ -z "$theirs_tail" ]]; then
  # Theirs appended nothing; ours is already correct.
  exit 0
fi

# Deduplicate: skip any theirs-tail lines already present in ours.
# This prevents double-registration when both branches added the same entry
# (e.g., two PRs each adding `serde = { version = "1", features = ["derive"] }`).
unique_tail=$(comm -23 \
  <(echo "$theirs_tail" | sort) \
  <(cat "$OURS" | sort) \
  | sort -n 2>/dev/null || echo "$theirs_tail")

# Restore original order (comm output is sorted; we want original append order).
# Strategy: filter theirs_tail to only lines not already in ours, preserving order.
ordered_unique_tail=""
while IFS= read -r line; do
  # Skip empty lines that are already handled by ours.
  if ! grep -qxF "$line" "$OURS" 2>/dev/null; then
    ordered_unique_tail="${ordered_unique_tail}${line}"$'\n'
  fi
done <<< "$theirs_tail"

# Remove trailing newline.
ordered_unique_tail="${ordered_unique_tail%$'\n'}"

if [[ -z "$ordered_unique_tail" ]]; then
  # All of theirs' additions were already in ours (e.g., both branches added
  # the exact same dependency); ours is correct as-is.
  exit 0
fi

# Append theirs' unique additions to ours.
printf '%s\n%s\n' "$(cat "$OURS")" "$ordered_unique_tail" > "$OURS"

exit 0
