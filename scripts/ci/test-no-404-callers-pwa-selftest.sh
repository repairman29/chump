#!/usr/bin/env bash
# test-no-404-callers-pwa-selftest.sh — INFRA-1470
# Self-test for test-no-404-callers-pwa.sh gate.
# Tests that the gate catches unmatched literals, parameter routes, templates, and segment mismatches.
set -euo pipefail

TMPDIR="$(mktemp -d)"
trap "rm -rf '$TMPDIR'" EXIT

test_case() {
  local name="$1"
  local should_pass="$2"  # true or false
  local tmpdir="$3"

  local output exit_code
  set +e
  output=$(ROOT="$tmpdir" bash scripts/ci/test-no-404-callers-pwa.sh 2>&1)
  exit_code=$?
  set -e

  if [ "$should_pass" = "true" ]; then
    if [ $exit_code -eq 0 ] && echo "$output" | grep -q "PASS"; then
      echo "✓ $name passed"
      return 0
    else
      echo "✗ $name failed: expected PASS but got:"
      echo "$output"
      return 1
    fi
  else
    if [ $exit_code -ne 0 ] && echo "$output" | grep -q "FAIL"; then
      echo "✓ $name passed (correctly failed)"
      return 0
    else
      echo "✗ $name failed: expected FAIL but got exit=$exit_code:"
      echo "$output"
      return 1
    fi
  fi
}

# Test 1: unmatched literal should FAIL
mkdir -p "$TMPDIR/t1/src/routes" "$TMPDIR/t1/web/v2"
cat > "$TMPDIR/t1/src/web_server.rs" <<EOF
.route("/api/known", ...)
EOF
cat > "$TMPDIR/t1/web/v2/app.js" <<EOF
fetch('/api/unknown')
EOF
test_case "Test 1: Unmatched literal" false "$TMPDIR/t1" || exit 1

# Test 2: matching literal should PASS
mkdir -p "$TMPDIR/t2/src/routes" "$TMPDIR/t2/web/v2"
cat > "$TMPDIR/t2/src/web_server.rs" <<EOF
.route("/api/status", ...)
EOF
cat > "$TMPDIR/t2/web/v2/app.js" <<EOF
fetch('/api/status')
EOF
test_case "Test 2: Matching literal" true "$TMPDIR/t2" || exit 1

# Test 3: {param} route should match
mkdir -p "$TMPDIR/t3/src/routes" "$TMPDIR/t3/web/v2"
cat > "$TMPDIR/t3/src/web_server.rs" <<EOF
.route("/api/user/{id}", ...)
EOF
cat > "$TMPDIR/t3/web/v2/app.js" <<EOF
fetch('/api/user/123')
EOF
test_case "Test 3: Parameter route" true "$TMPDIR/t3" || exit 1

# Test 4: ${x} template should match via seg_match
mkdir -p "$TMPDIR/t4/src/routes" "$TMPDIR/t4/web/v2"
cat > "$TMPDIR/t4/src/web_server.rs" <<'EOFA'
.route("/api/bot/{id}", ...)
EOFA
cat > "$TMPDIR/t4/web/v2/app.js" <<'EOFB'
fetch(`/api/bot/${botId}`)
EOFB
test_case "Test 4: Template literal" true "$TMPDIR/t4" || exit 1

# Test 5: segment count mismatch should FAIL
mkdir -p "$TMPDIR/t5/src/routes" "$TMPDIR/t5/web/v2"
cat > "$TMPDIR/t5/src/web_server.rs" <<EOF
.route("/api/bot/{id}/config", ...)
EOF
cat > "$TMPDIR/t5/web/v2/app.js" <<EOF
fetch('/api/bot/123')
EOF
test_case "Test 5: Segment count mismatch" false "$TMPDIR/t5" || exit 1

# Test 6: prefix match (trailing ${query} pattern)
mkdir -p "$TMPDIR/t6/src/routes" "$TMPDIR/t6/web/v2"
cat > "$TMPDIR/t6/src/web_server.rs" <<'EOFC'
.route("/api/search", ...)
EOFC
cat > "$TMPDIR/t6/web/v2/app.js" <<'EOFD'
fetch(`/api/search?${query}`)
EOFD
test_case "Test 6: Prefix with template" true "$TMPDIR/t6" || exit 1

# Test 7: wildcard route with {*path} should match
mkdir -p "$TMPDIR/t7/src/routes" "$TMPDIR/t7/web/v2"
cat > "$TMPDIR/t7/src/web_server.rs" <<EOF
.route("/api/data/{*path}", ...)
EOF
cat > "$TMPDIR/t7/web/v2/app.js" <<EOF
fetch('/api/data/foo/bar/baz')
EOF
test_case "Test 7: Wildcard route" true "$TMPDIR/t7" || exit 1

# Test 8: Multiple bad paths should report all
mkdir -p "$TMPDIR/t8/src/routes" "$TMPDIR/t8/web/v2"
cat > "$TMPDIR/t8/src/web_server.rs" <<EOF
.route("/api/valid", ...)
EOF
cat > "$TMPDIR/t8/web/v2/app.js" <<EOF
fetch('/api/bad1')
fetch('/api/bad2')
EOF
set +e
output=$(ROOT="$TMPDIR/t8" bash scripts/ci/test-no-404-callers-pwa.sh 2>&1)
set -e
if echo "$output" | grep -q "FAIL.*bad1" && echo "$output" | grep -q "FAIL.*bad2"; then
  echo "✓ Test 8: Multiple bad paths reported"
else
  echo "✗ Test 8 failed: not all bad paths reported"
  echo "$output"
  exit 1
fi

echo ""
echo "All selftest cases passed!"
