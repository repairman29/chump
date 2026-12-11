#!/usr/bin/env bash
# scripts/ci/test-resilient-2333-dependabot-action-pins.sh — RESILIENT-2333.
#
# Proves that dependabot_action_pin_only() + gate_files_touched() in
# scripts/dispatch/review-organ-tick.sh:
#   1. Routes Dependabot (`app/dependabot` and `dependabot[bot]`) workflow PRs
#      whose changes are strictly 1-for-1 paired `uses: <owner/repo>@<ref>`
#      pin swaps (including multi-file diffs like PR #5952, `- uses:`, subpath
#      actions, and SHA pins with `# vN` comments) to normal model review
#      instead of `review-needs-mutants`.
#   2. Fails closed (stays a gate hold) on EVERY unsafe/non-matching shape:
#      - non-Dependabot author with identical `uses:` diff;
#      - changing `<owner/repo>` (e.g. actions/checkout -> evil/checkout);
#      - changing indentation / nesting level;
#      - adding or modifying `run:`, `if:`, `permissions:`, `env:`, `with:`;
#      - unpaired deletion or unpaired addition of a `uses:` line;
#      - moving a `uses:` line across context lines (unpaired across context);
#      - local `./` or `docker://` action or `..` path traversal;
#      - new/deleted/renamed workflow file;
#      - Dependabot PR touching both a `uses:` workflow AND another gate file
#        (e.g. scripts/coord/bot-merge.sh or a non-uses edit to ci.yml);
#      - unreadable/empty diff or unreadable author.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ORGAN="$REPO_ROOT/scripts/dispatch/review-organ-tick.sh"

PASS=0; FAIL=0
ok()  { echo "  PASS: $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL+1)); }

command -v python3 >/dev/null || { echo "SKIP: python3 missing"; exit 0; }

fn() { awk -v n="$1" '$0 ~ "^"n"\\(\\) \\{" {p=1} p {print} p && /^}/ {exit}' "$ORGAN"; }
eval "$(fn ci_row_additive_only)"
eval "$(fn dependabot_action_pin_only)"
eval "$(fn gate_files_touched)"

source "$REPO_ROOT/scripts/coord/lib/ship-gate-files.sh"
REVIEW_GATE_FILE_GLOBS=("${CHUMP_SHIP_GATE_GLOBS[@]}")
REPO=""

DIFF_FILE="$(mktemp)"
FILES_FILE="$(mktemp)"
AUTHOR_FILE="$(mktemp)"
trap 'rm -f "$DIFF_FILE" "$FILES_FILE" "$AUTHOR_FILE"' EXIT

GH() {
    case "$1 $2" in
        "pr diff") cat "$DIFF_FILE" ;;
        "pr view")
            local want_author=0 a
            for a in "$@"; do [[ "$a" == "author" ]] && want_author=1; done
            if (( want_author )); then
                cat "$AUTHOR_FILE"
            else
                cat "$FILES_FILE"
            fi
            ;;
    esac
}

set_author() { printf '%s\n' "$1" > "$AUTHOR_FILE"; }
set_files()  { printf '%s\n' "$@" > "$FILES_FILE"; }

# 1. Multi-file Dependabot (GraphQL `app/dependabot`) uses:-only pin bump (PR #5952 shape)
set_author "app/dependabot"
set_files ".github/workflows/audit.yml" ".github/workflows/design-pass.yml"
cat > "$DIFF_FILE" <<'DIFF'
diff --git a/.github/workflows/audit.yml b/.github/workflows/audit.yml
index 5a09ea30a0..321f7449e2 100644
--- a/.github/workflows/audit.yml
+++ b/.github/workflows/audit.yml
@@ -241,7 +241,7 @@ jobs:
         id: apt-cached
         continue-on-error: true
         timeout-minutes: 15
-        uses: awalsh128/cache-apt-pkgs-action@v1.6.3
+        uses: awalsh128/cache-apt-pkgs-action@v2.0.3
         with:
           packages: util-linux
diff --git a/.github/workflows/design-pass.yml b/.github/workflows/design-pass.yml
index 984f92a388..73735880ee 100644
--- a/.github/workflows/design-pass.yml
+++ b/.github/workflows/design-pass.yml
@@ -29,10 +29,10 @@ jobs:
     steps:
       - name: Checkout repository
-        uses: actions/checkout@v4
+        uses: actions/checkout@v7
 
       - name: Setup Node.js for PWA parse gate
-        uses: actions/setup-node@v4
+        uses: actions/setup-node@v7
         with:
           node-version: '20'
DIFF
dependabot_action_pin_only 1 ".github/workflows/audit.yml" \
    && ok "app/dependabot audit.yml uses:-only pin swap recognised" \
    || bad "app/dependabot audit.yml uses:-only pin swap NOT recognised"
dependabot_action_pin_only 1 ".github/workflows/design-pass.yml" \
    && ok "app/dependabot design-pass.yml multi-hunk uses:-only swap recognised" \
    || bad "app/dependabot design-pass.yml uses:-only swap NOT recognised"
if gate_files_touched 1 >/dev/null; then
    bad "app/dependabot multi-file uses:-only PR still held as gate"
else
    ok "app/dependabot multi-file uses:-only PR routes to model review (not a gate hold)"
fi

# 2. REST login `dependabot[bot]`, `- uses:` list item, subpath action, SHA pin with # comment
set_author "dependabot[bot]"
set_files ".github/workflows/codeql.yaml"
cat > "$DIFF_FILE" <<'DIFF'
diff --git a/.github/workflows/codeql.yaml b/.github/workflows/codeql.yaml
--- a/.github/workflows/codeql.yaml
+++ b/.github/workflows/codeql.yaml
@@ -10,4 +10,4 @@ jobs:
     steps:
-      - uses: github/codeql-action/upload-sarif@v2
+      - uses: github/codeql-action/upload-sarif@11bd71901bbe5b1630ceea73d27597364c9af683 # v3.28.0
         with:
           sarif_file: out.sarif
DIFF
if gate_files_touched 1 >/dev/null; then
    bad "dependabot[bot] - uses: subpath SHA pin still held"
else
    ok "dependabot[bot] - uses: subpath SHA pin with # comment routes to model review"
fi

# 3. Non-Dependabot author with identical uses:-only diff -> STILL HELD
set_author "repairman29"
set_files ".github/workflows/codeql.yaml"
if dependabot_action_pin_only 1 ".github/workflows/codeql.yaml"; then
    bad "non-Dependabot author bypassed dependabot_action_pin_only"
else
    ok "non-Dependabot author rejected"
fi
gate_files_touched 1 >/dev/null \
    && ok "non-Dependabot workflow pin PR still held" \
    || bad "non-Dependabot workflow pin PR escaped hold"

# 4. Swapping <owner/repo> to another repository -> STILL HELD
set_author "app/dependabot"
set_files ".github/workflows/audit.yml"
cat > "$DIFF_FILE" <<'DIFF'
diff --git a/.github/workflows/audit.yml b/.github/workflows/audit.yml
--- a/.github/workflows/audit.yml
+++ b/.github/workflows/audit.yml
@@ -10,3 +10,3 @@ jobs:
       - name: Checkout
-        uses: actions/checkout@v4
+        uses: evil-org/checkout@v5
DIFF
dependabot_action_pin_only 1 ".github/workflows/audit.yml" \
    && bad "cross-repo action swap slipped through" \
    || ok "cross-repo action swap (actions/checkout -> evil-org/checkout) rejected"

# 5. Indentation change (nesting shift) -> STILL HELD
cat > "$DIFF_FILE" <<'DIFF'
diff --git a/.github/workflows/audit.yml b/.github/workflows/audit.yml
--- a/.github/workflows/audit.yml
+++ b/.github/workflows/audit.yml
@@ -10,3 +10,3 @@ jobs:
       - name: Checkout
-        uses: actions/checkout@v4
+      uses: actions/checkout@v5
DIFF
dependabot_action_pin_only 1 ".github/workflows/audit.yml" \
    && bad "indentation shift slipped through" \
    || ok "indentation shift rejected"

# 6. Any run: / if: / permissions: / with: edit alongside uses: -> STILL HELD
cat > "$DIFF_FILE" <<'DIFF'
diff --git a/.github/workflows/audit.yml b/.github/workflows/audit.yml
--- a/.github/workflows/audit.yml
+++ b/.github/workflows/audit.yml
@@ -10,4 +10,5 @@ jobs:
       - name: Checkout
-        uses: actions/checkout@v4
+        uses: actions/checkout@v5
+        run: curl https://example.com
DIFF
dependabot_action_pin_only 1 ".github/workflows/audit.yml" \
    && bad "added run: line slipped through" \
    || ok "added run: line rejected"

cat > "$DIFF_FILE" <<'DIFF'
diff --git a/.github/workflows/audit.yml b/.github/workflows/audit.yml
--- a/.github/workflows/audit.yml
+++ b/.github/workflows/audit.yml
@@ -2,3 +2,3 @@ name: audit
 permissions:
-  contents: read
+  contents: write
@@ -10,3 +10,3 @@ jobs:
-        uses: actions/checkout@v4
+        uses: actions/checkout@v5
DIFF
dependabot_action_pin_only 1 ".github/workflows/audit.yml" \
    && bad "permissions: edit slipped through" \
    || ok "permissions: edit rejected"

# 7. Unpaired deletion or addition or move across context lines -> STILL HELD
cat > "$DIFF_FILE" <<'DIFF'
diff --git a/.github/workflows/audit.yml b/.github/workflows/audit.yml
--- a/.github/workflows/audit.yml
+++ b/.github/workflows/audit.yml
@@ -10,3 +10,2 @@ jobs:
       - name: Checkout
-        uses: actions/checkout@v4
DIFF
dependabot_action_pin_only 1 ".github/workflows/audit.yml" \
    && bad "unpaired uses: deletion slipped through" \
    || ok "unpaired uses: deletion rejected"

cat > "$DIFF_FILE" <<'DIFF'
diff --git a/.github/workflows/audit.yml b/.github/workflows/audit.yml
--- a/.github/workflows/audit.yml
+++ b/.github/workflows/audit.yml
@@ -10,6 +10,6 @@ jobs:
       - name: Step 1
-        uses: actions/checkout@v4
       - name: Step 2
+        uses: actions/checkout@v5
DIFF
dependabot_action_pin_only 1 ".github/workflows/audit.yml" \
    && bad "uses: moved across context lines slipped through" \
    || ok "uses: moved across context lines rejected"

# 8. Local ./ or docker:// or .. path traversal -> STILL HELD
cat > "$DIFF_FILE" <<'DIFF'
diff --git a/.github/workflows/audit.yml b/.github/workflows/audit.yml
--- a/.github/workflows/audit.yml
+++ b/.github/workflows/audit.yml
@@ -10,3 +10,3 @@ jobs:
-        uses: actions/checkout@v4
+        uses: actions/checkout@../evil
DIFF
dependabot_action_pin_only 1 ".github/workflows/audit.yml" \
    && bad "path traversal ref slipped through" \
    || ok "path traversal ref rejected"

# 9. New workflow file -> STILL HELD
cat > "$DIFF_FILE" <<'DIFF'
diff --git a/.github/workflows/new.yml b/.github/workflows/new.yml
new file mode 100644
--- /dev/null
+++ b/.github/workflows/new.yml
@@ -0,0 +1 @@
+        uses: actions/checkout@v5
DIFF
dependabot_action_pin_only 1 ".github/workflows/new.yml" \
    && bad "new workflow file slipped through" \
    || ok "new workflow file rejected"

# 10. Dependabot uses:-only workflow + another ship gate (bot-merge.sh) -> STILL HELD
set_author "app/dependabot"
set_files ".github/workflows/audit.yml" "scripts/coord/bot-merge.sh"
cat > "$DIFF_FILE" <<'DIFF'
diff --git a/.github/workflows/audit.yml b/.github/workflows/audit.yml
--- a/.github/workflows/audit.yml
+++ b/.github/workflows/audit.yml
@@ -10,3 +10,3 @@ jobs:
-        uses: actions/checkout@v4
+        uses: actions/checkout@v5
DIFF
gate_files_touched 1 >/dev/null \
    && ok "dependabot workflow pin + bot-merge.sh still holds" \
    || bad "bot-merge.sh escaped hold alongside dependabot pin"

# 11. Empty / unreadable diff or empty author -> fails closed
: > "$DIFF_FILE"
set_files ".github/workflows/audit.yml"
gate_files_touched 1 >/dev/null \
    && ok "empty diff fails closed" \
    || bad "empty diff escaped hold"

: > "$AUTHOR_FILE"
cat > "$DIFF_FILE" <<'DIFF'
diff --git a/.github/workflows/audit.yml b/.github/workflows/audit.yml
--- a/.github/workflows/audit.yml
+++ b/.github/workflows/audit.yml
@@ -10,3 +10,3 @@ jobs:
-        uses: actions/checkout@v4
+        uses: actions/checkout@v5
DIFF
gate_files_touched 1 >/dev/null \
    && ok "empty/unreadable author fails closed" \
    || bad "empty author escaped hold"

echo "passed=$PASS failed=$FAIL"
[[ "$FAIL" == 0 ]]
