#!/usr/bin/env bash
# Print the comments on a PR that the pipeline's own accounts posted, oldest
# first. This is how the pipeline's agent reads the thread: anyone can comment on
# a public PR, so a comment that looks like a phase report counts as one only
# when one of these accounts wrote it.
# Usage: REPO=owner/name PR=123 pipeline_comments.sh      (gh auth from GH_TOKEN)
# Exit 1 when the thread cannot be read, never a partial or an empty "success".
set -euo pipefail

# The bot account posts from the workflow's steps, github-actions[bot] from the
# agent, which holds the run's own token.
ACCOUNTS='["magmadevs-bot","github-actions[bot]"]'

: "${REPO:?set REPO=owner/name}" "${PR:?set PR=number}"
# Read whole before printing: --paginate can fail after the first page.
if ! thread="$(gh api --paginate "repos/$REPO/issues/$PR/comments?per_page=100")"; then
  echo "pipeline_comments: could not read the comments on $REPO#$PR" >&2
  exit 1
fi
printf '%s' "$thread" | jq -r --argjson accounts "$ACCOUNTS" '
  .[] | select(.user.login as $who | $accounts | index($who))
      | "===== \(.user.login), \(.created_at) =====\n\(.body)\n"'
