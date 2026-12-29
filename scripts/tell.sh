#!/usr/bin/env bash
# Opens an issue about a run that has failed. GitHub mails a failed run only to whoever started it: a release is started by
# the App and the nightly stop by the clock, so nobody would hear of them. While the issue is open, the next failure of
# the same kind is a comment on it.
#   GH_TOKEN=... tell.sh "<title>" "<what to look at first>"
# Needs GITHUB_REPOSITORY, GITHUB_RUN_ID and GITHUB_SERVER_URL.
set -euo pipefail

title=$1 advice=$2
people=radov02,DominikkMaximus
github() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if gh "$@"; then return; fi
    sleep $((attempt * ${TELL_PAUSE:-5}))
  done
  gh "$@"
}

text="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID

$advice"
# Only the issues of the workflows, since anybody may open one. Not "gh issue list --author app/github-actions", which finds
# those of deleted accounts, and not a search, whose index is minutes behind.
open=$(TITLE=$title github api --method GET "repos/$GITHUB_REPOSITORY/issues" --field state=open --field per_page=100 \
  --field 'creator=github-actions[bot]' --jq 'map(select(.pull_request == null and .title == env.TITLE)) | first | .number // empty')
if [[ -n "$open" ]]; then
  github issue comment "$open" --repo "$GITHUB_REPOSITORY" --body "$text"
  exit 0
fi
# Without the names when one of them cannot be assigned any more.
github issue create --repo "$GITHUB_REPOSITORY" --title "$title" --body "$text" --assignee "$people" \
  || github issue create --repo "$GITHUB_REPOSITORY" --title "$title" --body "$text"
