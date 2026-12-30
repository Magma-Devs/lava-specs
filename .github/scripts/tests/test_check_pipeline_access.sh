#!/usr/bin/env bash
# Unit tests for check_pipeline_access.sh, with gh stubbed. Exit non-zero on any failure.
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$HERE/check_pipeline_access.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
fail=0
# LEVEL / FORK are what gh answers; "error" makes that call fail.
cat > "$TMP/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "api repos/o/r/collaborators/alice/permission --jq .permission") answer="$LEVEL" ;;
  "pr view 7 --repo o/r --json isCrossRepository --jq .isCrossRepository") answer="$FORK" ;;
  *) echo "unexpected gh call: $*" >&2; exit 9 ;;
esac
[ "$answer" != "error" ] || exit 1
echo "$answer"
STUB
chmod +x "$TMP/gh"
check() { # $1=label $2=want; the rest is the environment
  local label="$1" want="allowed=$2" out; shift 2
  out="$(env PATH="$TMP:$PATH" REPO=o/r "$@" bash "$SCRIPT" 2>/dev/null)"
  if [ "$out" = "$want" ]; then echo "ok   - $label"; else echo "FAIL - $label (want $want, got '$out')"; fail=1; fi
}
comment=(EVENT=issue_comment PR=7 COMMENTER=alice)
check "a writer's command runs"            true  "${comment[@]}" LEVEL=write FORK=false
check "an admin's command runs"            true  "${comment[@]}" LEVEL=admin FORK=false
check "a reader's command does not"        false "${comment[@]}" LEVEL=read  FORK=false
check "no access does not"                 false "${comment[@]}" LEVEL=none  FORK=false
check "an empty level does not"            false "${comment[@]}" LEVEL=      FORK=false
check "an unreadable level does not"       false "${comment[@]}" LEVEL=error FORK=false
check "a writer's command on a fork's PR"  false "${comment[@]}" LEVEL=write FORK=true
check "an unreadable PR"                   false "${comment[@]}" LEVEL=write FORK=error
check "a PR opened from this repository"   true  EVENT=pull_request HEAD_REPO=o/r
check "a PR opened from a fork"            false EVENT=pull_request HEAD_REPO=mallory/r
check "a PR whose fork is deleted"         false EVENT=pull_request HEAD_REPO=
check "another event"                      false EVENT=push HEAD_REPO=o/r
exit $fail
