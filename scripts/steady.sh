#!/usr/bin/env bash
# Waits until no run of "cluster" switches the cluster on or off any more, or restarts services for new Secrets, then prints its
# state as power.sh does: Running or Stopped, and Changing when nobody could say in all that time.
#   GH_TOKEN=... steady.sh
# A start ends as soon as everything answered twice in a row. A version released in its last minute may come in after that, so
# the run that has released it has to look for itself.
# Needs GITHUB_REPOSITORY, and what power.sh needs.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
until=$((SECONDS + ${STEADY_MINUTES:-40} * 60))

# How many runs are at it. The job "stop-later" makes its run wait for hours, but then it is "waiting" and not "in_progress".
switching() {
  gh api "repos/$GITHUB_REPOSITORY/actions/workflows/cluster.yml/runs?status=in_progress" \
    --jq '[.workflow_runs[] | select(.display_title | test("^Cluster (on|off|secrets)"))] | length'
}

while true; do
  runs=$(switching) || runs=unknown
  if [[ "$runs" == 0 ]]; then
    # AKS may be updating itself; the version comes in all the same. Meanwhile somebody may press the button.
    state=$(POWER_MINUTES=${POWER_MINUTES:-15} bash "$here/power.sh" settled)
    runs=$(switching) || runs=unknown
    if [[ "$runs" == 0 ]]; then
      echo "$state"
      exit 0
    fi
  fi
  if ((SECONDS >= until)); then
    echo Changing
    exit 0
  fi
  echo "a run of \"cluster\" is at work ($runs), waiting for its end" >&2
  sleep "${STEADY_PAUSE:-30}"
done
