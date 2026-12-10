#!/usr/bin/env bash
# scripts/ci/test-resilient-2332-diff-line-mutants.sh — RESILIENT-2332.
#
# End-to-end hermetic proof for mutants-organ-tick.sh + _diff_line_mutants.py:
#   1. Non-Rust bash gate PR (scripts/coord/bot-merge.sh) with pinning test -> KILLED record posted,
#      accepted by review-organ-tick.sh's mutant_record_satisfies(), idempotent on 2nd tick.
#   2. Weak test that still passes under mutation -> SURVIVED record posted (never false KILLED).
#   3. YAML workflow gate PR (.github/workflows/review-hold.yml) with pinning test -> KILLED.
#   4. 0-mutant Rust gate PR (crates/chump-preflight/src/preflight.rs static row) when cargo-mutants
#      runs cleanly with empty caught/missed -> falls back to diff-line + test-preflight-ci-parity.sh -> KILLED.
#   5. Fail-closed: cargo-mutants error/crash on Rust gate PR -> NEVER falls back, posts nothing.
#   6. Fail-closed: failing baseline test -> posts nothing (never false KILLED).
#   7. Fail-closed: no candidate test scripts -> posts nothing (stays held).
#   8. Direct runner invariants: path-traversal test rejected, comment-only diff fails closed,
#      target file restored byte-for-byte, zero CHUMP_* env reads in _diff_line_mutants.py.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ORGAN="$REPO_ROOT/scripts/dispatch/mutants-organ-tick.sh"
RUNNER="$REPO_ROOT/scripts/dispatch/_diff_line_mutants.py"
REVIEW_ORGAN="$REPO_ROOT/scripts/dispatch/review-organ-tick.sh"

PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }

command -v git >/dev/null || { echo "SKIP: git missing"; exit 0; }
command -v jq  >/dev/null || { echo "SKIP: jq missing"; exit 0; }
command -v python3 >/dev/null || { echo "SKIP: python3 missing"; exit 0; }

TMP="$(mktemp -d)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

mkdir -p "$TMP/bin" "$TMP/data" "$TMP/home"
export HOME="$TMP/home" CHUMP_AMBIENT_LOG="$TMP/ambient.jsonl"

# Build a real bare origin + cloned work repo containing the real scripts under test.
git init -q --bare "$TMP/origin.git"
git init -q "$TMP/work"
(
    cd "$TMP/work"
    git config user.email "test@example.com"
    git config user.name "Test"
    mkdir -p scripts/dispatch scripts/coord/lib scripts/ci .github/workflows crates/chump-preflight/src
    cp "$ORGAN" scripts/dispatch/mutants-organ-tick.sh
    cp "$RUNNER" scripts/dispatch/_diff_line_mutants.py
    cp "$REPO_ROOT/scripts/coord/lib/ship-gate-files.sh" scripts/coord/lib/ship-gate-files.sh
    cat > scripts/coord/bot-merge.sh <<'BM'
#!/usr/bin/env bash
set -euo pipefail
echo "ok"
BM
    chmod +x scripts/coord/bot-merge.sh
    cat > .github/workflows/audit.yml <<'AU'
name: audit
jobs:
  audit:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
AU
    cat > crates/chump-preflight/src/preflight.rs <<'RS'
pub const GATES: &[(&str, &str)] = &[
    ("base", "scripts/ci/test-base.sh"),
];
RS
    cat > scripts/ci/test-preflight-ci-parity.sh <<'PAR'
#!/usr/bin/env bash
set -euo pipefail
grep -q 'test-base.sh' crates/chump-preflight/src/preflight.rs
PAR
    chmod +x scripts/ci/test-preflight-ci-parity.sh
    git add .
    git commit -q -m "base"
    git branch -M main
    git remote add origin "$TMP/origin.git"
    git push -q origin main
)

# Helper: create a PR branch on origin + write gh stub fixtures ($TMP/data/<pr>.{json,diff}).
make_pr_branch() {
    local pr="$1" branch="$2"
    shift 2
    (
        cd "$TMP/work"
        git checkout -q -B "$branch" main
        "$@"
        git add -A
        git commit -q -m "pr $pr"
        git push -q origin "$branch"
        local sha
        sha="$(git rev-parse HEAD)"
        git diff main...HEAD > "$TMP/data/$pr.diff"
        local files_json
        files_json="$(git diff --name-only main...HEAD | python3 -c 'import json,sys; print(json.dumps([{"path": l.strip()} for l in sys.stdin if l.strip()]))')"
        OUT_FILE="$TMP/data/$pr.json" PR="$pr" BRANCH="$branch" SHA="$sha" FILES_JSON="$files_json" python3 -c '
import json, os
d = {
    "number": int(os.environ["PR"]),
    "headRefName": os.environ["BRANCH"],
    "headRefOid": os.environ["SHA"],
    "files": json.loads(os.environ["FILES_JSON"]),
    "comments": [],
}
with open(os.environ["OUT_FILE"], "w") as fh:
    json.dump(d, fh)
'
        git checkout -q main
    )
}

# PR 101: bash gate (bot-merge.sh) + strong pinning test -> KILLED
pr101_edit() {
    cat >> scripts/coord/bot-merge.sh <<'EOF'
if [[ "${1:-}" == "bad" ]]; then
    exit 1
fi
EOF
    cat > scripts/ci/test-gate-pin.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
bash scripts/coord/bot-merge.sh good >/dev/null
if bash scripts/coord/bot-merge.sh bad >/dev/null 2>&1; then
    exit 1
fi
EOF
    chmod +x scripts/ci/test-gate-pin.sh
}
make_pr_branch 101 "chump/pr-101" pr101_edit

# PR 102: bash gate + weak test -> SURVIVED (never false KILLED)
pr102_edit() {
    cat >> scripts/coord/bot-merge.sh <<'EOF'
if [[ "${1:-}" == "bad" ]]; then
    exit 1
fi
EOF
    cat > scripts/ci/test-weak-pin.sh <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x scripts/ci/test-weak-pin.sh
}
make_pr_branch 102 "chump/pr-102" pr102_edit

# PR 103: YAML workflow gate (.github/workflows/review-hold.yml) + pinning test -> KILLED
pr103_edit() {
    cat > .github/workflows/review-hold.yml <<'EOF'
name: review-hold
jobs:
  hold:
    runs-on: ubuntu-latest
    steps:
      - name: Check hold
        if: github.event_name == 'pull_request'
        run: |
          exit 1
EOF
    cat > scripts/ci/test-review-hold-pin.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
grep -q "if: github.event_name == 'pull_request'" .github/workflows/review-hold.yml
grep -q "exit 1" .github/workflows/review-hold.yml
EOF
    chmod +x scripts/ci/test-review-hold-pin.sh
}
make_pr_branch 103 "chump/pr-103" pr103_edit

# PR 104: 0-mutant Rust gate (preflight.rs static table row) + parity test -> KILLED via fallback
pr104_edit() {
    cat > crates/chump-preflight/src/preflight.rs <<'EOF'
pub const GATES: &[(&str, &str)] = &[
    ("base", "scripts/ci/test-base.sh"),
    ("doorbell", "scripts/ci/test-doorbell.sh"),
];
EOF
    cat > scripts/ci/test-preflight-ci-parity.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
grep -q 'test-base.sh' crates/chump-preflight/src/preflight.rs
grep -q 'test-doorbell.sh' crates/chump-preflight/src/preflight.rs
EOF
    chmod +x scripts/ci/test-preflight-ci-parity.sh
}
make_pr_branch 104 "chump/pr-104" pr104_edit

# PR 105: Rust gate when cargo-mutants crashes (no mutants.out) -> fail closed, NEVER fall back
make_pr_branch 105 "chump/pr-105" pr104_edit

# PR 106: bash gate + failing baseline test -> fail closed, posts nothing
pr106_edit() {
    cat >> scripts/coord/bot-merge.sh <<'EOF'
if [[ "${1:-}" == "bad" ]]; then
    exit 1
fi
EOF
    cat > scripts/ci/test-red-baseline.sh <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
    chmod +x scripts/ci/test-red-baseline.sh
}
make_pr_branch 106 "chump/pr-106" pr106_edit

# PR 107: workflow-only diff with zero candidate tests -> fail closed, posts nothing
pr107_edit() {
    cat > .github/workflows/audit.yml <<'EOF'
name: audit
jobs:
  audit:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v7
EOF
}
make_pr_branch 107 "chump/pr-107" pr107_edit

# Stub gh CLI
cat > "$TMP/bin/gh" <<GH
#!/usr/bin/env bash
case "\$1 \$2" in
  "pr diff")
    cat "$TMP/data/\$3.diff"
    exit 0 ;;
  "pr view")
    n="\$3"; f="$TMP/data/\$n.json"; [[ -f "\$f" ]] || exit 1
    jq=""; while (( \$# )); do [[ "\$1" == --jq ]] && jq="\$2"; shift; done
    if [[ -n "\$jq" ]]; then jq -r "\$jq" "\$f"; else cat "\$f"; fi
    exit 0 ;;
  "pr comment")
    n="\$3"; bf=""; args=("\$@")
    for ((i=0;i<\${#args[@]};i++)); do [[ "\${args[i]}" == --body-file ]] && bf="\${args[i+1]}"; done
    if [[ -n "\$bf" ]]; then
        echo "=== COMMENT ===" >> "$TMP/comments-\$n.log"
        cat "\$bf" >> "$TMP/comments-\$n.log"
        BODY_FILE="\$bf" DATA_FILE="$TMP/data/\$n.json" python3 -c '
import json, os
f = os.environ["DATA_FILE"]
d = json.load(open(f))
body = open(os.environ["BODY_FILE"]).read()
d.setdefault("comments", []).append({"body": body, "author": {"login": "organbot"}, "createdAt": "2026-12-10T00:00:00Z"})
json.dump(d, open(f, "w"))
'
    fi
    exit 0 ;;
esac
exit 0
GH

# Stub cargo-mutants (empty clean mutants.out = 0 real mutants)
cat > "$TMP/bin/cargo-mutants-zero" <<'CMZ'
#!/usr/bin/env bash
mkdir -p mutants.out
: > mutants.out/caught.txt
: > mutants.out/missed.txt
: > mutants.out/timeout.txt
exit 0
CMZ

# Stub cargo-mutants (crash without producing mutants.out)
cat > "$TMP/bin/cargo-mutants-crash" <<'CMC'
#!/usr/bin/env bash
echo "simulated cargo-mutants failure" >&2
exit 1
CMC

chmod +x "$TMP/bin/"*

run_organ() {
    local cm_bin="$1"; shift
    PATH="$TMP/bin:$PATH" bash "$TMP/work/scripts/dispatch/mutants-organ-tick.sh" \
        --self-login organbot --cargo-mutants-bin "$cm_bin" --diff-budget-secs 60 "$@" \
        >"$TMP/last.out" 2>&1
}

# 1. PR 101: bash gate + pinning test -> KILLED + accepted by review-organ + idempotent
run_organ "$TMP/bin/cargo-mutants-zero" --pr 101
if [[ -f "$TMP/comments-101.log" ]] && grep -qE '^scripts/coord/bot-merge\.sh:[0-9]+:.*\(diff-line\) KILLED$' "$TMP/comments-101.log"; then
    ok "PR 101 (bash gate + pinning test): posted KILLED diff-line record"
else
    bad "PR 101: expected KILLED record (got: $(cat "$TMP/comments-101.log" 2>/dev/null; cat "$TMP/last.out"))"
fi

# Cross-organ contract check: review-organ's mutant_record_satisfies() accepts the posted record
fn() { awk -v n="$1" '$0 ~ "^"n"\\(\\) \\{" {p=1} p {print} p && /^}/ {exit}' "$REVIEW_ORGAN"; }
eval "$(fn mutant_record_satisfies)"
ORGAN_LOGIN="organbot"
REPO=""
GH() { PATH="$TMP/bin:$PATH" gh "$@"; }
PID101="$(git patch-id --stable < "$TMP/data/101.diff" | awk 'NR==1{print $1}')"
SHA101="$(jq -r '.headRefOid' "$TMP/data/101.json")"
if mutant_record_satisfies 101 "$SHA101" "$PID101"; then
    ok "PR 101: posted diff-line record is ACCEPTED by review-organ mutant_record_satisfies()"
else
    bad "PR 101: review-organ mutant_record_satisfies() rejected the posted record"
fi

# Idempotency on 2nd tick
run_organ "$TMP/bin/cargo-mutants-zero" --pr 101
cnt101="$(grep -c '^=== COMMENT ===$' "$TMP/comments-101.log" 2>/dev/null || echo 0)"
[[ "$cnt101" == "1" ]] \
    && ok "PR 101: second tick is idempotent (still 1 comment)" \
    || bad "PR 101: duplicate comment posted on 2nd tick (count=$cnt101)"

# 2. PR 102: weak test -> SURVIVED (never false KILLED)
run_organ "$TMP/bin/cargo-mutants-zero" --pr 102
if [[ -f "$TMP/comments-102.log" ]] && grep -qE '\(diff-line\) SURVIVED$' "$TMP/comments-102.log" && ! grep -q 'KILLED' "$TMP/comments-102.log"; then
    ok "PR 102 (weak test): posted honest SURVIVED record (zero false KILLED)"
else
    bad "PR 102: expected SURVIVED-only record (got: $(cat "$TMP/comments-102.log" 2>/dev/null; cat "$TMP/last.out"))"
fi

# 3. PR 103: YAML workflow gate -> KILLED
run_organ "$TMP/bin/cargo-mutants-zero" --pr 103
if [[ -f "$TMP/comments-103.log" ]] && grep -qE '^\.github/workflows/review-hold\.yml:[0-9]+:.*\(diff-line\) KILLED$' "$TMP/comments-103.log"; then
    ok "PR 103 (YAML workflow gate + pinning test): posted KILLED diff-line record"
else
    bad "PR 103: expected KILLED record for review-hold.yml (got: $(cat "$TMP/comments-103.log" 2>/dev/null; cat "$TMP/last.out"))"
fi

# 4. PR 104: 0-mutant Rust gate (preflight.rs static row) -> fallback -> KILLED
run_organ "$TMP/bin/cargo-mutants-zero" --pr 104
if [[ -f "$TMP/comments-104.log" ]] && grep -qE '^crates/chump-preflight/src/preflight\.rs:[0-9]+:.*\(diff-line\) KILLED$' "$TMP/comments-104.log"; then
    ok "PR 104 (0-mutant Rust static table): fell back cleanly and posted KILLED record"
else
    bad "PR 104: expected KILLED fallback record for preflight.rs (got: $(cat "$TMP/comments-104.log" 2>/dev/null; cat "$TMP/last.out"))"
fi

# 5. PR 105: cargo-mutants crash on Rust gate -> fail closed, NEVER fall back
run_organ "$TMP/bin/cargo-mutants-crash" --pr 105
if [[ ! -e "$TMP/comments-105.log" ]]; then
    ok "PR 105 (cargo-mutants crash on .rs gate): failed closed, did NOT bypass via diff-line"
else
    bad "PR 105: bypassed crashed cargo-mutants and posted a record!"
fi

# 6. PR 106: failing baseline test -> fail closed, posts nothing
run_organ "$TMP/bin/cargo-mutants-zero" --pr 106
if [[ ! -e "$TMP/comments-106.log" ]]; then
    ok "PR 106 (failing baseline test): failed closed, posted nothing"
else
    bad "PR 106: posted a record despite red baseline!"
fi

# 7. PR 107: no candidate test scripts -> fail closed, posts nothing
run_organ "$TMP/bin/cargo-mutants-zero" --pr 107
if [[ ! -e "$TMP/comments-107.log" ]]; then
    ok "PR 107 (no candidate test scripts): failed closed, posted nothing"
else
    bad "PR 107: posted a record with zero candidate tests!"
fi

# 8. Direct _diff_line_mutants.py invariants
# 8a. Reject test path outside scripts/ci/test-*.sh or with ..
out_trav="$(python3 "$RUNNER" --worktree "$TMP/work" --diff-file "$TMP/data/101.diff" \
    --gate-file scripts/coord/bot-merge.sh --test-script ../evil.sh --test-script scripts/coord/bot-merge.sh 2>/dev/null || true)"
[[ -z "$out_trav" ]] \
    && ok "runner rejects non-test/traversal --test-script paths (fail closed)" \
    || bad "runner accepted invalid --test-script path: $out_trav"

# 8b. Comment-only diff produces 0 viable mutants -> fail closed
cat > "$TMP/comment-only.diff" <<'CD'
diff --git a/scripts/coord/bot-merge.sh b/scripts/coord/bot-merge.sh
--- a/scripts/coord/bot-merge.sh
+++ b/scripts/coord/bot-merge.sh
@@ -1,3 +1,4 @@
 #!/usr/bin/env bash
 set -euo pipefail
+# just a comment
 echo "ok"
CD
cp -r "$TMP/work" "$TMP/wt-cmt"
printf '#!/usr/bin/env bash\nset -euo pipefail\n# just a comment\necho "ok"\n' > "$TMP/wt-cmt/scripts/coord/bot-merge.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$TMP/wt-cmt/scripts/ci/test-cmt.sh"
if python3 "$RUNNER" --worktree "$TMP/wt-cmt" --diff-file "$TMP/comment-only.diff" \
    --gate-file scripts/coord/bot-merge.sh --test-script scripts/ci/test-cmt.sh >/dev/null 2>&1; then
    bad "comment-only diff unexpectedly succeeded"
else
    ok "comment-only diff yields zero viable mutants and fails closed"
fi

# 8c. Byte-for-byte restoration of mutated gate file
cp -r "$TMP/work" "$TMP/wt-restore"
( cd "$TMP/wt-restore" && git checkout -q origin/chump/pr-101 )
before_hash="$(sha256sum "$TMP/wt-restore/scripts/coord/bot-merge.sh" | awk '{print $1}')"
python3 "$RUNNER" --worktree "$TMP/wt-restore" --diff-file "$TMP/data/101.diff" \
    --gate-file scripts/coord/bot-merge.sh --test-script scripts/ci/test-gate-pin.sh >/dev/null 2>&1 || true
after_hash="$(sha256sum "$TMP/wt-restore/scripts/coord/bot-merge.sh" | awk '{print $1}')"
[[ "$before_hash" == "$after_hash" ]] \
    && ok "runner restores mutated gate file byte-for-byte after execution" \
    || bad "mutated gate file was not restored ($before_hash != $after_hash)"

# 8d. Standing rule: zero CHUMP_* env var reads in _diff_line_mutants.py
if grep -qE 'os\.environ.*CHUMP_|os\.getenv.*CHUMP_' "$RUNNER"; then
    bad "_diff_line_mutants.py reads a CHUMP_* env var (standing rule violation)"
else
    ok "_diff_line_mutants.py has zero CHUMP_* env var reads"
fi

echo "passed=$PASS failed=$FAIL"
[[ "$FAIL" == 0 ]]
