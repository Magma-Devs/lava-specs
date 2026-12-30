#!/usr/bin/env bash
# Decide whether spec_pipeline.yml may run for this event. Prints allowed=true
# or allowed=false, and the reason on stderr. Anything it cannot read is a "no".
#   pull_request   the PR's branch is in this repository
#   issue_comment  the commenter can write here, and so is the PR's branch
# Env: EVENT, REPO, and HEAD_REPO (pull_request) or PR + COMMENTER
# (issue_comment), with GH_TOKEN for gh.
set -uo pipefail

decide() { printf 'allowed=%s\n' "$1"; echo "$2" >&2; exit 0; }

case "${EVENT:-}" in
  pull_request)
    if [ -n "${REPO:-}" ] && [ "${HEAD_REPO:-}" = "$REPO" ]; then
      decide true "the PR's branch is in $REPO"
    fi
    decide false "the PR's branch is in '${HEAD_REPO:-unknown}', not in this repository" ;;
  issue_comment)
    # The endpoint reports maintain as "write" and triage as "read".
    if ! level="$(gh api "repos/$REPO/collaborators/$COMMENTER/permission" --jq .permission 2>/dev/null)"; then
      decide false "could not read ${COMMENTER:-the commenter}'s access to ${REPO:-the repository}"
    fi
    case "$level" in
      admin|write) ;;
      *) decide false "$COMMENTER has '$level' access; a /rerun-* command needs write" ;;
    esac
    # The pipeline checks out and pushes the PR's branch BY NAME in this
    # repository, and a fork's branch can share a name with one here.
    if ! fork="$(gh pr view "$PR" --repo "$REPO" --json isCrossRepository --jq .isCrossRepository 2>/dev/null)"; then
      decide false "could not read PR ${PR:-?}"
    fi
    [ "$fork" = "false" ] || decide false "PR $PR comes from a fork"
    decide true "$COMMENTER has $level access" ;;
  *) decide false "unexpected event '${EVENT:-}'" ;;
esac
