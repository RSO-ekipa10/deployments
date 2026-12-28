#!/usr/bin/env bash
# Says whether a nightly stop leaves the cluster alone: skip=true in GITHUB_OUTPUT. In doubt it goes off.
#   GH_TOKEN=... not-tonight.sh
# Needs GITHUB_REPOSITORY; KEEP_RUNNING_UNTIL is a date or empty.
set -euo pipefail

skip() {
  echo "skip=true" >> "$GITHUB_OUTPUT"
  echo "::notice::the cluster keeps running: $1"
  exit 0
}

if [[ "${KEEP_RUNNING_UNTIL:-}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
  # All three runs of a night count as the evening it began with: the last one comes after midnight.
  evening=$(date -d "12 hours ago" +%F)
  if [[ "$evening" < "$KEEP_RUNNING_UNTIL" ]]; then skip "KEEP_RUNNING_UNTIL is $KEEP_RUNNING_UNTIL"; fi
elif [[ -n "${KEEP_RUNNING_UNTIL:-}" ]]; then
  echo "::warning::KEEP_RUNNING_UNTIL is not a date like 2027-01-31"
fi

# GitHub starts the last run of a night in the middle of the morning, when somebody may be at work again. Whoever started
# the cluster in the last four hours has a stop of their own (scripts/stop-later.sh), unless they cancelled the run.
started=$(gh api "repos/$GITHUB_REPOSITORY/actions/workflows/cluster.yml/runs?event=workflow_dispatch&per_page=100" \
  --jq '[.workflow_runs[] | select(.display_title == "Cluster on" and .conclusion != "cancelled") | .run_started_at] | max // empty') \
  || { echo "::warning::GitHub does not say when the cluster was started last"; started=""; }
if [[ -n "$started" ]]; then
  minutes=$((($(date +%s) - $(date -d "$started" +%s)) / 60))
  if ((minutes < 240)); then skip "started $minutes minutes ago, and off again four hours after that"; fi
fi
echo "Nobody has asked for the cluster: it goes off."
