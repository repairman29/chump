#!/usr/bin/env bash
# merge-driver-pre-commit-add-guard.sh — INFRA-310
#
# Custom merge driver for scripts/git-hooks/pre-commit conflicts.
# When multiple agents append new guard blocks (e.g., 'if [ ... ]; then ... fi'
# checks) at the end of the file, both can be kept.
#
# Algorithm:
#   1. Standard 3-way merge. Clean → use it (every hunk lands where it belongs).
#   2. Otherwise, if both sides only appended to the ancestor → ours + theirs' tail.
#   3. Otherwise decline, leaving conflict markers for a human.
#
# Earlier versions appended every line theirs added to the end of the file, so an
# edit to an existing guard "merged" as a stray line and its real change was lost.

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

# Sanity checks
if [[ ! -f "$ANCESTOR" ]] || [[ ! -f "$OURS" ]] || [[ ! -f "$THEIRS" ]]; then
  exit 1
fi

merged="$(mktemp "${TMPDIR:-/tmp}/merge-guard.XXXXXX")" || exit 1
trap 'rm -f "$merged"' EXIT

if git merge-file -p "$OURS" "$ANCESTOR" "$THEIRS" > "$merged" 2>/dev/null; then
  cat "$merged" > "$OURS"
  exit 0
fi

ancestor_bytes=$(($(wc -c < "$ANCESTOR")))
starts_with_ancestor() { head -c "$ancestor_bytes" "$1" | cmp -s - "$ANCESTOR"; }

if starts_with_ancestor "$OURS" && starts_with_ancestor "$THEIRS"; then
  tail -c +"$((ancestor_bytes + 1))" "$THEIRS" > "$merged"
  # Never glue theirs' first line onto an unterminated last line of ours.
  if [[ -n "$(tail -c 1 "$OURS")" ]]; then echo >> "$OURS"; fi
  cat "$merged" >> "$OURS"
  exit 0
fi

refuse
