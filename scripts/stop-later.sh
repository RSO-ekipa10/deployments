#!/usr/bin/env bash
# Stops the cluster some hours after a start, unless somebody has started it again since. Runs in the environment
# stop-later, whose wait timer holds the job back that long.
#   GH_TOKEN=... stop-later.sh
# Needs GITHUB_REPOSITORY and GITHUB_RUN_ID; KEEP_RUNNING_UNTIL is a date or empty.
set -euo pipefail

say() { echo "$1" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"; }
runs=repos/$GITHUB_REPOSITORY/actions

today=$(date +%F)
if [[ "${KEEP_RUNNING_UNTIL:-}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && ! "$today" > "$KEEP_RUNNING_UNTIL" ]]; then
  say "The cluster keeps running: KEEP_RUNNING_UNTIL is $KEEP_RUNNING_UNTIL."
  exit 0
fi

# A start by a second person, or after a stop in between, has a timer of its own. One that was cancelled has none: its job
# stop-later went with it.
newest=$(gh api "$runs/workflows/cluster.yml/runs?event=workflow_dispatch&per_page=100" \
  --jq '[.workflow_runs[] | select(.display_title == "Cluster on" and .conclusion != "cancelled") | .id] | max // empty')
if ((${newest:-0} > GITHUB_RUN_ID)); then
  say "Run $newest has started the cluster since. It has a stop of its own."
  exit 0
fi

# GitHub makes an environment that is not there, without a timer, and this job would stop what has just started.
began=$(gh api "$runs/runs/$GITHUB_RUN_ID" --jq .run_started_at)
minutes=$((($(date +%s) - $(date -d "$began" +%s)) / 60))
if ((minutes < 180)); then
  say "::error::Only $minutes minutes since the start: the environment stop-later has no wait timer. Nothing was stopped."
  exit 1
fi

gh workflow run cluster.yml --repo "$GITHUB_REPOSITORY" --ref main --field action=off
say "On for $((minutes / 60)) h $((minutes % 60)) min: the run \"Cluster off\" stops it now."
