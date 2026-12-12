#!/usr/bin/env bash
# blocked-retriage.sh — RESILIENT-2244: the consumer for INFRA-3832 auto-blocks.
#
# INFRA-3832 parks a gap (status=blocked) after N consecutive non-ship cycles.
# Before this organ nothing ever read the blocked set (1,235 parked, 3 P0). Now
# a block carries "Block-Expires: <ISO>" (offense-ledger.sh, default 7d) and this
# organ re-triages every expired block — never silently:
#   * first time, effort < m (or after a decompose round)  -> REOPEN once, with
#     the last failure recorded as evidence
#   * effort >= m, never decomposed                         -> route to DECOMPOSE
#     (ambient decompose_request; stays blocked with a fresh expiry)
#   * already re-picked / decomposed and expired again      -> CLOSE (wontfix)
#     with a written reason
# Every outcome lands in the gap notes AND an ambient `blocked_retriage` event.
# Blocks WITHOUT an INFRA-3832 / retriage stamp (hand blocks) are left alone.
#
# Usage:
#   blocked-retriage.sh [--apply] [--max N] [--json]   plan (default) / act
#   blocked-retriage.sh --gauge                        health gauge; exit 1 when
#       blocked > CHUMP_BLOCKED_MAX_PCT (default 10) % of open+blocked
# Env: CHUMP_BIN, CHUMP_AMBIENT_LOG, CHUMP_AUTO_BLOCK_TTL_DAYS (7),
#      CHUMP_RETRIAGE_MAX (per-run cap, default 50; 0 = unlimited, for the
#      one-time sweep), CHUMP_RETRIAGE_NOW (test clock), CHUMP_RETRIAGE_RUN_DECOMPOSE=1.
set -uo pipefail

CHUMP_BIN="${CHUMP_BIN:-chump}"
REPO_ROOT="${CHUMP_REPO:-${REPO_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || echo "$PWD")}}"
AMB="${CHUMP_AMBIENT_LOG:-$REPO_ROOT/.chump-locks/ambient.jsonl}"
TTL="${CHUMP_AUTO_BLOCK_TTL_DAYS:-7}"
MAX="${CHUMP_RETRIAGE_MAX:-50}"
MODE=plan; GAUGE=0; JSON=0
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) MODE=apply ;;
    --gauge) GAUGE=1 ;;
    --json) JSON=1 ;;
    --max) MAX="${2:-50}"; shift ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
  shift
done

gap_json() { "$CHUMP_BIN" gap list --status "$1" --json 2>/dev/null || echo '[]'; }

if [ "$GAUGE" = 1 ]; then
  B="$(gap_json blocked | python3 -c 'import json,sys;print(len(json.load(sys.stdin)))' 2>/dev/null || echo 0)"
  O="$(gap_json open | python3 -c 'import json,sys;print(len(json.load(sys.stdin)))' 2>/dev/null || echo 0)"
  T=$(( B + O )); PCT_MAX="${CHUMP_BLOCKED_MAX_PCT:-10}"
  PCT=0; [ "$T" -gt 0 ] && PCT=$(( B * 100 / T ))
  echo "blocked=$B open=$O share=${PCT}% threshold=${PCT_MAX}%"
  [ "$T" -gt 0 ] && [ $(( B * 100 )) -gt $(( PCT_MAX * T )) ] && exit 1
  exit 0
fi

PLAN="$(gap_json blocked | CHUMP_RETRIAGE_NOW="${CHUMP_RETRIAGE_NOW:-}" TTL="$TTL" python3 -c '
import json,sys,re,os
from datetime import datetime,timedelta,timezone
def P(s): return datetime.strptime(s,"%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
now=P(os.environ["CHUMP_RETRIAGE_NOW"]) if os.environ.get("CHUMP_RETRIAGE_NOW") else datetime.now(timezone.utc)
ttl=int(os.environ.get("TTL") or 7)
rank={"P0":0,"P1":1,"P2":2,"P3":3}
out=[]
for g in json.load(sys.stdin):
    lines=[l for l in (g.get("notes") or "").splitlines()]
    ev=[l for l in lines if "INFRA-3832 auto-block" in l or "RESILIENT-2244 retriage" in l]
    if not ev: continue                      # hand block: not ours
    last=ev[-1]
    m=re.search(r"\[(\d{4}-\d\d-\d\dT[\d:]+Z)\]",last)
    e=re.search(r"Block-Expires: (\d{4}-\d\d-\d\dT[\d:]+Z)",last)
    if e: exp=P(e.group(1))
    elif m: exp=P(m.group(1))+timedelta(days=ttl)
    else: exp=now                            # no stamp at all => treat as expired
    if exp>now: continue
    reop=sum("RESILIENT-2244 retriage: reopened" in l for l in lines)
    deco=sum("RESILIENT-2244 retriage: decompose" in l for l in lines)
    eff=(g.get("effort") or "").lower()
    big=eff in ("m","l","xl")
    if big and deco==0: act="decompose"; why="effort=%s never decomposed; route to decompose"%eff
    elif reop==0: act="reopen"; why="expired block, re-pick once"
    else: act="close"; why="expired again after reopen=%d decompose=%d; closing wontfix"%(reop,deco)
    ev0=[l for l in ev if "INFRA-3832 auto-block" in l]
    fail=re.sub(r"\s+"," ",(ev0[-1] if ev0 else last))[:220]
    out.append((rank.get(g.get("priority"),9),g["id"],act,why,fail))
out.sort()
for r,i,a,w,f in out: print("\t".join((i,a,w,f)))
')"

emit() { # gap action reason
  mkdir -p "$(dirname "$AMB")" 2>/dev/null || true
  printf '{"event":"INFO","kind":"blocked_retriage","ts":"%s","session":"%s","gap_id":"%s","action":"%s","reason":"%s"}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${CHUMP_SESSION_ID:-blocked-retriage}" "$1" "$2" "$(printf '%s' "$3" | tr -d '"\\')" >> "$AMB" 2>/dev/null || true
}

n=0
while IFS=$'\t' read -r id act why fail; do
  [ -n "$id" ] || continue
  if [ "$MAX" != 0 ] && [ "$n" -ge "$MAX" ]; then break; fi
  n=$((n+1))
  if [ "$MODE" = plan ]; then printf '%s\t%s\t%s\n' "$id" "$act" "$why"; continue; fi
  ok=1
  case "$act" in
    reopen)
      "$CHUMP_BIN" gap set "$id" --status open --add-note "RESILIENT-2244 retriage: reopened (re-pick once). Evidence — last failure: ${fail}" >/dev/null 2>&1 || ok=0 ;;
    decompose)
      exp="$(date -u -d "+${TTL} days" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%Y-%m-%dT%H:%M:%SZ)"
      "$CHUMP_BIN" gap set "$id" --add-note "RESILIENT-2244 retriage: decompose requested (effort>=m). Evidence — last failure: ${fail}. Block-Expires: ${exp}" >/dev/null 2>&1 || ok=0
      if [ "$ok" = 1 ]; then
        printf '{"event":"INFO","kind":"decompose_request","ts":"%s","session":"blocked-retriage","gap_id":"%s","reason":"auto-block expired"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$id" >> "$AMB" 2>/dev/null || true
        [ "${CHUMP_RETRIAGE_RUN_DECOMPOSE:-0}" = 1 ] && "$CHUMP_BIN" gap decompose "$id" >/dev/null 2>&1 || true
      fi ;;
    close)
      "$CHUMP_BIN" gap set "$id" --status wontfix --add-note "RESILIENT-2244 retriage: closed wontfix — ${why}. Evidence — last failure: ${fail}" >/dev/null 2>&1 || ok=0 ;;
  esac
  if [ "$ok" = 1 ]; then emit "$id" "$act" "$why"; echo "$id $act"; else echo "$id $act FAILED" >&2; fi
done <<< "$PLAN"
[ "$JSON" = 1 ] && echo "{\"processed\":$n}"
exit 0
