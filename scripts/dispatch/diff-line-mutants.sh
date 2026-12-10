#!/usr/bin/env bash
# diff-line-mutants.sh — RESILIENT-2332: diff-line mutant runner for the
# mutants organ. cargo-mutants only mutates Rust fn bodies, so PRs that touch
# only shell/YAML/etc. ship-gate files logged nothing-to-mutate and stayed on
# review-needs-mutants forever. This mutates just the ADDED lines of a diff.
#
# usage: diff-line-mutants.sh --root DIR --base REF --file PATH [--file PATH...]
#            [--budget-secs N] [--max-per-file N] [--test-cmd CMD]
# DIR is a checkout of the PR head. For each added line of each file that a
# mutation operator applies to, apply ONE mutation, run the test command
# (default: every scripts/ci/test-*.sh naming the file's basename), restore.
#   test fails  -> "<file>:<line> <op> KILLED"
#   test passes -> "<file>:<line> <op> SURVIVED"
# Unviable mutants (shell that no longer parses) are dropped. Fail closed:
# no covering test, or a baseline run that fails => prints nothing, exit 1.
set -uo pipefail
ROOT=""; BASE=""; BUDGET=600; MAXPF=12; TEST_CMD=""
declare -a FILES=()
while (( $# )); do
    case "$1" in
        --root) ROOT="$2"; shift 2 ;;
        --base) BASE="$2"; shift 2 ;;
        --file) FILES+=("$2"); shift 2 ;;
        --budget-secs) BUDGET="$2"; shift 2 ;;
        --max-per-file) MAXPF="$2"; shift 2 ;;
        --test-cmd) TEST_CMD="$2"; shift 2 ;;
        *) echo "[diff-line-mutants] unknown arg '$1'" >&2; exit 2 ;;
    esac
done
[[ -d "$ROOT" && -n "$BASE" && ${#FILES[@]} -gt 0 ]] || { echo "usage: --root --base --file" >&2; exit 2; }
cd "$ROOT" || exit 1
DEADLINE=$(( $(date +%s) + BUDGET ))

# mutate_line <file> <lineno> — rewrites the line in place; prints the op name,
# or nothing (rc 1) when no operator applies. First matching operator wins.
mutate_line() {
    python3 - "$1" "$2" <<'PY'
import sys
path, n = sys.argv[1], int(sys.argv[2])
lines = open(path, encoding="utf-8", errors="surrogateescape").read().split("\n")
l = lines[n-1]
if not l.strip() or l.lstrip().startswith("#"):
    sys.exit(1)
ops = [("-eq","-ne"),("-ne","-eq"),("-lt","-ge"),("-ge","-lt"),("-gt","-le"),("-le","-gt"),
       ("==","!="),("!=","=="),("&&","||"),("||","&&"),("exit 0","exit 1"),("return 0","return 1"),
       ("true","false"),("false","true"),(" -z "," -n "),(" -n "," -z ")]
for a, b in ops:
    if a in l:
        lines[n-1] = l.replace(a, b, 1)
        print(f"{a}->{b}")
        break
else:
    lines[n-1] = ""      # no operator: delete-line mutant
    print("delete-line")
open(path, "w", encoding="utf-8", errors="surrogateescape").write("\n".join(lines))
PY
}

run_tests() {
    local f="$1" t
    if [[ -n "$TEST_CMD" ]]; then timeout 300s bash -c "$TEST_CMD" >/dev/null 2>&1; return $?; fi
    local base; base="$(basename "$f")"
    local any=1
    for t in $(grep -l -F -- "$base" scripts/ci/test-*.sh 2>/dev/null); do
        any=0; timeout 300s bash "$t" >/dev/null 2>&1 || return 1
    done
    return $any   # 0 = all pass, 1 = fail; no test found => 1 handled by has_tests
}
has_tests() {
    [[ -n "$TEST_CMD" ]] && return 0
    grep -l -F -- "$(basename "$1")" scripts/ci/test-*.sh >/dev/null 2>&1
}

total=0
for f in "${FILES[@]}"; do
    [[ -f "$f" ]] || continue
    has_tests "$f" || { echo "[diff-line-mutants] no covering test for $f — skip" >&2; continue; }
    run_tests "$f" || { echo "[diff-line-mutants] baseline test run FAILS for $f — skip" >&2; continue; }
    mapfile -t added < <(git diff -U0 "$BASE" -- "$f" | awk '
        /^@@/ { match($0, /\+[0-9]+(,[0-9]+)?/); s=substr($0,RSTART+1,RLENGTH-1); split(s,p,","); ln=p[1]; cnt=(p[2]==""?1:p[2]); next }
        /^\+\+\+/ {next}
        /^\+/ { if (cnt>0) print ln; ln++; next }')
    cp "$f" "$f.orig-mut"
    done_f=0
    for n in "${added[@]}"; do
        (( done_f >= MAXPF )) && break
        (( $(date +%s) >= DEADLINE )) && break
        op="$(mutate_line "$f" "$n")" || { cp "$f.orig-mut" "$f"; continue; }
        viable=1
        case "$f" in *.sh) bash -n "$f" 2>/dev/null || viable=0 ;; esac
        if (( viable )); then
            done_f=$((done_f+1))
            if run_tests "$f"; then printf '%s:%s %s SURVIVED\n' "$f" "$n" "$op"
            else printf '%s:%s %s KILLED\n' "$f" "$n" "$op"; fi
            total=$((total+1))
        fi
        cp "$f.orig-mut" "$f"
    done
    rm -f "$f.orig-mut"
done
(( total > 0 ))
