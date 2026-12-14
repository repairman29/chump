#!/usr/bin/env bash
# EFFECTIVE-218: chump-commit.sh's post-`cargo fmt` re-stage must stay scoped to
# the declared argv (no `git add -A`), and must fail loud if fmt touched files
# outside it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
S="$ROOT/scripts/coord/chump-commit.sh"
fail=0

# Text checks on the script
sed -n '/INFRA-1833: auto-fmt-on-commit/,/INFRA-1853/p' "$S" | grep -q 'git add -A' \
  && { echo "FAIL: bare git add -A still in auto-fmt block"; fail=1; }
grep -q 'OUTSIDE the declared argv' "$S" || { echo "FAIL: no loud outside-argv diagnostic"; fail=1; }

# Behavioral: run the REAL chump-commit.sh in a scratch repo with a stub cargo.
d="$(mktemp -d)"; trap 'rm -rf "$d"' EXIT
cd "$d"
git init -q .
git config user.email t@t
git config user.name t

# Create stub cargo that modifies files (simulates fmt behavior)
mkdir -p bin
cat > bin/cargo << 'CARGO_STUB'
#!/usr/bin/env bash
if [[ "$1" == "fmt" ]]; then
  IFS=: read -ra TOUCH_LIST <<< "${CARGO_FMT_TOUCH_LIST:-}"
  for f in "${TOUCH_LIST[@]}"; do
    [[ -n "$f" ]] && echo "fmt" >> "$f"
  done
fi
CARGO_STUB
chmod +x bin/cargo
export PATH="$d/bin:$PATH"

# Initialize repo
echo base > foo.rs
echo base > other.rs
git add .
git commit -qm init

# Test 1: fmt touches only files in argv — should succeed
echo "=== Test 1: fmt touches only in-argv files ===" >&2
git checkout -q foo.rs other.rs  # Reset to baseline
echo "content" > foo.rs
git add foo.rs

export CARGO_FMT_TOUCH_LIST="foo.rs"
if "$S" foo.rs -m "test commit" 2>&1 | head -20; then
  # Verify the commit happened and contains only foo.rs
  if git show --name-only --format= HEAD | grep -q foo.rs; then
    if ! git show --name-only --format= HEAD | grep -q other.rs; then
      echo "✓ Test 1 passed: committed foo.rs only" >&2
    else
      echo "FAIL: Test 1 other.rs in commit" >&2
      fail=1
    fi
  else
    echo "FAIL: Test 1 foo.rs not in commit" >&2
    fail=1
  fi
else
  echo "FAIL: Test 1 command failed" >&2
  fail=1
fi

# Test 2: fmt touches files outside argv — must exit 1
echo "=== Test 2: fmt touches outside-argv files ===" >&2
git checkout -q foo.rs other.rs
echo "content2" > foo.rs
git add foo.rs

export CARGO_FMT_TOUCH_LIST="foo.rs:other.rs"
set +e
"$S" foo.rs -m "test commit 2" 2>&1 | head -20
rc=$?
set -e

if [[ $rc -eq 1 ]]; then
  echo "✓ Test 2 passed: exit code 1 when fmt touches outside-argv files" >&2
  # Verify: no commit should have been created (HEAD should still be Test 1 commit)
  if git show HEAD --format=%s | grep -q "test commit 2"; then
    echo "FAIL: Test 2 should not have committed" >&2
    fail=1
  fi
else
  echo "FAIL: Test 2 exit code was $rc, expected 1" >&2
  fail=1
fi

[[ $fail -eq 0 ]] && echo "PASS: test-chump-commit-argv-scope" || exit 1
