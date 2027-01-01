#!/usr/bin/env bash
# Regression tests for tool/check_freshness.py (CI-3): a docs-only commit
# landing on main while a build runs must not lose that build's release, while
# a code change after the built commit must still refuse publication.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/dearth-freshness.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "test_check_freshness: $*" >&2; exit 1; }
expect_rc() { # <expected> <label> <command...>
  local want="$1" label="$2"
  shift 2
  set +e
  "$@" >"$TMP/out" 2>"$TMP/err"
  local got=$?
  set -e
  if [[ $got -ne $want ]]; then
    cat "$TMP/out" "$TMP/err" >&2
    fail "$label: expected exit $want, got $got"
  fi
}

# Build a disposable history: A -> B (docs only) -> C (code), plus D (docs
# branch from A), E (code file renamed into docs/) and G (docs -> code rename).
REPO="$TMP/repo"
mkdir -p "$REPO"
git -C "$REPO" init -q
git -C "$REPO" config user.email test@example.invalid
git -C "$REPO" config user.name Test
git -C "$REPO" config commit.gpgsign false
mkdir -p "$REPO/apps/dearth_app/lib" "$REPO/docs/images" "$REPO/skills/demo"
printf 'void main() {}\n' > "$REPO/apps/dearth_app/lib/main.dart"
printf 'readme\n' > "$REPO/README.md"
printf 'guide\n' > "$REPO/docs/guide.md"
printf 'skill\n' > "$REPO/skills/demo/SKILL.md"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m A
git -C "$REPO" tag A

printf 'readme 2\n' >> "$REPO/README.md"
printf 'guide 2\n' >> "$REPO/docs/guide.md"
printf 'png\n' > "$REPO/docs/images/pic.png"
printf 'skill 2\n' >> "$REPO/skills/demo/SKILL.md"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m B-docs
git -C "$REPO" tag B

printf '// code change\n' >> "$REPO/apps/dearth_app/lib/main.dart"
git -C "$REPO" commit -qam C-code
git -C "$REPO" tag C

git -C "$REPO" checkout -q -b side A
printf 'branch docs\n' >> "$REPO/docs/guide.md"
git -C "$REPO" commit -qam D-docs-branch
git -C "$REPO" tag D
git -C "$REPO" checkout -q -b rename-out A
mkdir -p "$REPO/docs/moved"
git -C "$REPO" mv apps/dearth_app/lib/main.dart docs/moved/main.dart
git -C "$REPO" commit -qm E-code-to-docs
git -C "$REPO" tag E
git -C "$REPO" checkout -q -b rename-in A
printf '// old docs file\n' > "$REPO/docs/old.dart"
git -C "$REPO" add docs/old.dart
git -C "$REPO" commit -qm F-add-docs-dart
git -C "$REPO" mv docs/old.dart apps/dearth_app/lib/old.dart
git -C "$REPO" commit -qm G-docs-to-code
git -C "$REPO" tag G

# Fake `gh api repos/test/repo/compare/<base>...<head>` backed by that repo.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'PY'
#!/usr/bin/env python3
import json
import os
import subprocess
import sys

args = sys.argv[1:]
if len(args) < 2 or args[0] != "api":
    print("fake gh: only `api repos/.../compare/...` is implemented", file=sys.stderr)
    sys.exit(1)
api = args[1]
prefix = "repos/test/repo/compare/"
if not api.startswith(prefix) or "..." not in api:
    print(f"fake gh: unsupported api path {api}", file=sys.stderr)
    sys.exit(1)
base, head = api[len(prefix):].split("...", 1)
repo = os.environ["FAKE_REPO"]

def git(*argv, check=True):
    return subprocess.run(
        ["git", "-C", repo, *argv],
        capture_output=True,
        text=True,
        check=check,
    )

if git("cat-file", "-e", base + "^{commit}", check=False).returncode != 0:
    print("HTTP 404: Not Found", file=sys.stderr)
    sys.exit(1)
if git("cat-file", "-e", head + "^{commit}", check=False).returncode != 0:
    print("HTTP 404: Not Found", file=sys.stderr)
    sys.exit(1)

base_sha = git("rev-parse", base + "^{commit}").stdout.strip()
head_sha = git("rev-parse", head + "^{commit}").stdout.strip()
if base_sha == head_sha:
    payload = {"status": "identical", "ahead_by": 0, "behind_by": 0, "files": []}
else:
    is_ancestor = lambda a, b: git("merge-base", "--is-ancestor", a, b, check=False).returncode == 0
    if is_ancestor(base, head):
        status = "ahead"
        ahead = int(git("rev-list", "--count", f"{base}..{head}").stdout)
        behind = 0
    elif is_ancestor(head, base):
        status = "behind"
        ahead = 0
        behind = int(git("rev-list", "--count", f"{head}..{base}").stdout)
    else:
        status = "diverged"
        ahead = int(git("rev-list", "--count", f"{base}..{head}").stdout)
        behind = int(git("rev-list", "--count", f"{head}..{base}").stdout)
    files = []
    diff = git("diff", "--name-status", "-M", base, head)
    for line in diff.stdout.splitlines():
        parts = line.split("\t")
        if parts[0].startswith(("R", "C")) and len(parts) >= 3:
            files.append({"filename": parts[2], "previous_filename": parts[1], "status": "renamed"})
        elif len(parts) >= 2:
            files.append({"filename": parts[1], "status": parts[0]})
    payload = {"status": status, "ahead_by": ahead, "behind_by": behind, "files": files}
print(json.dumps(payload))
PY
chmod +x "$TMP/bin/gh"

run_freshness() {
  PATH="$TMP/bin:$PATH" GITHUB_REPOSITORY=test/repo FAKE_REPO="$REPO" \
    python3 "$ROOT/tool/check_freshness.py" "$1" "$2"
}

expect_rc 0 "same commit is fresh" run_freshness A A
expect_rc 0 "docs-only advance (markdown, docs/**, skills/**) is accepted" run_freshness A B
grep -q "docs-only" "$TMP/out" || fail "docs-only advance did not explain itself"
expect_rc 1 "code change after built commit is refused" run_freshness A C
grep -q "non-doc change" "$TMP/err" || fail "code change refusal lacked explanation"
expect_rc 1 "code change after a docs-only commit is refused" run_freshness B C
expect_rc 1 "diverged main is refused" run_freshness C D
expect_rc 1 "renaming a code file into docs is refused" run_freshness A E
grep -q "apps/dearth_app/lib/main.dart" "$TMP/err" || fail "code->docs rename did not name the old code path"
expect_rc 1 "renaming a docs file into code is refused" run_freshness A G
expect_rc 1 "missing main ref fails closed" run_freshness A does-not-exist

# Compare responses capped at 300 files are refused rather than guessed at.
python3 - "$ROOT/tool" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import check_freshness
files = [{"filename": f"docs/{i}.md"} for i in range(check_freshness.COMPARE_FILE_LIMIT)]
problem = check_freshness.check_payload(
    {"status": "ahead", "behind_by": 0, "ahead_by": 2, "files": files},
    "a" * 40,
    "b" * 40,
)
assert problem and "truncated" in problem, problem
PY

# All four workflow freshness checks must use the shared helper.
count=$(grep -c 'python3 tool/check_freshness.py "\$GITHUB_SHA" "\$main"' "$ROOT/.github/workflows/build.yml" || true)
[[ "$count" -eq 4 ]] || fail "expected 4 freshness guard calls in build.yml, found $count"
if grep -q '\[ "\$main" = "\$GITHUB_SHA" \]' "$ROOT/.github/workflows/build.yml"; then
  fail "build.yml still compares raw main/GITHUB_SHA pointers"
fi

echo "check_freshness regression tests: ok"
