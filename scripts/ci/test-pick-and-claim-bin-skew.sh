#!/usr/bin/env bash
# test-pick-and-claim-bin-skew.sh — CREDIBLE-1703
# A stale target/release/chump that rejects --role must be skipped (chump_bin_skew),
# fall through to PATH, and a failing claim must count as claim_cmd_failed, not claim_race_lost.
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FAIL=0
ok() { echo "[PASS] $1"; }; bad() { echo "[FAIL] $1"; FAIL=1; }

# Fake script_repo mirroring layout, with a stale binary in target/release.
mkdir -p "$TMP/repo/scripts/dispatch" "$TMP/repo/target/release" "$TMP/bin" "$TMP/home"
cp "$REPO_ROOT"/scripts/dispatch/_*.py "$TMP/repo/scripts/dispatch/"
cat > "$TMP/repo/target/release/chump" <<'SH'
#!/usr/bin/env bash
echo "chump claim: unknown flag: --role" >&2; exit 2
SH
cat > "$TMP/bin/chump" <<'SH'
#!/usr/bin/env bash
if [[ "$1 $2" == "claim --help" ]]; then echo "usage: chump claim --role R --lease-only"; exit 0; fi
exit 0
SH
chmod +x "$TMP/repo/target/release/chump" "$TMP/bin/chump"

out="$(cd "$TMP/repo/scripts/dispatch" && HOME="$TMP/home" PATH="$TMP/bin:$PATH" AMBIENT_JSONL="$TMP/amb.jsonl" \
  python3 -I -c '
import sys; sys.path.insert(0,".")
import _pick_and_claim_gap as m
print(m._resolve_chump_bin())' 2>/dev/null)"
[[ "$out" == "$TMP/bin/chump" ]] && ok "stale binary skipped, PATH fallback" || bad "resolver returned '$out'"
grep -q '"kind":"chump_bin_skew"' "$TMP/amb.jsonl" && ok "chump_bin_skew emitted" || bad "no chump_bin_skew event"

# claim failure classification with the stale binary forced via CHUMP_BIN
res="$(cd "$TMP/repo/scripts/dispatch" && CHUMP_BIN="$TMP/repo/target/release/chump" python3 -I -c '
import sys; sys.path.insert(0,".")
import pathlib, _pick_and_claim_gap as m
ok = m.try_claim_gap("X-1","s",pathlib.Path("'"$TMP"'/locks"))
print(ok, m.LAST_CLAIM_FAILURE[0])')"
[[ "$res" == "False claim_cmd_failed" ]] && ok "unknown flag -> claim_cmd_failed" || bad "got '$res'"
exit $FAIL
