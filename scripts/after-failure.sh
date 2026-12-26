#!/usr/bin/env bash
# Says why versions have failed, and writes the ones before them back (ADR-048).
#   GH_TOKEN=... after-failure.sh <application>:<version>...
# The arguments are the lines await.sh writes into AWAIT_FAILED. Needs a checkout with its history, and GITHUB_REPOSITORY.
# Exit code: 0 when a version was taken back, 1 when none was.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
code=1
say() { tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"; }
get() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if kubectl get application "$1" --namespace argocd --output json; then return; fi
    sleep $((attempt * 2))
  done
  echo "The cluster gives no answer about $1, so nothing is taken back." | say >&2
  return 1
}
# With blue/green the sync only says that its time was over. Why the version got no users stands in the Rollout, and in
# what the test before the switch has printed.
before_the_switch() {
  local rollouts runs versions namespace job
  # Neither kind is there when no service is updated blue/green.
  rollouts=$(kubectl get rollouts.argoproj.io --all-namespaces --selector "app.kubernetes.io/instance=$1" --output json 2> /dev/null) || return 0
  runs=$(kubectl get analysisruns.argoproj.io --all-namespaces --output json 2> /dev/null) || return 0
  jq -r '.items[] | select(.status.phase != "Healthy") | "- Rollout/\(.metadata.name): \(.status.message)"' <<< "$rollouts" | cut -c1-600
  versions=$(jq -c '[.items[] | "\(.metadata.namespace) \(.status.currentPodHash)"]' <<< "$rollouts")
  while read -r namespace job; do
    echo '```'
    kubectl logs "job/$job" --namespace "$namespace" --tail=20 2>&1 | cut -c1-300
    echo '```'
  done < <(jq -r --argjson versions "$versions" '.items[]
    | select("\(.metadata.namespace) \(.metadata.labels["rollouts-pod-template-hash"])" | IN($versions[]))
    | .status.metricResults[]? | select(.phase == "Failed" or .phase == "Error")
    | .measurements[-1].metadata // empty | "\(.["job-namespace"]) \(.["job-name"])"' <<< "$runs")
}
# The versions whose sync has passed, the smoke test included, the newest last. Argo CD keeps ten.
passed='.status.history[]? | if .sources then (.sources[] | select(.ref) | .targetRevision) else .source.targetRevision end'

for failed in "$@"; do
  name=${failed%%:*} version=${failed#*:}
  echo "### $name failed" | say
  application=$(get "$name") || continue
  jq -r '.status | (.operationState.message // empty),
    (.operationState.syncResult.resources[]? | select(.status == "SyncFailed" or .hookPhase == "Failed") | "- \(.kind)/\(.name): \(.message)"),
    (.conditions[]? | select(.type | endswith("Error")) | "- \(.message)")' <<< "$application" | cut -c1-600 | say
  # Only an explanation: without it the version is taken back all the same.
  before_the_switch "$name" | say || true
  # The values of these two are in the repository gateway and come with its version.
  service=$name
  case $name in traefik | cert-manager) service=gateway ;; esac
  # Only what a pipeline has released: a change by a person, or a version taken back already, is for a person.
  if [[ "$(git log -1 --format=%s -- "apps/versions/$service.yaml")" != "Release $service "* ]]; then
    echo "No pipeline has released this, so nothing is taken back." | say
    continue
  fi
  if jq -e --arg version "$version" "[$passed] | index(\$version) != null" <<< "$application" > /dev/null; then
    echo "Commit ${version:0:7} has worked before. The cause is a neighbour, a parameter or a change in this repository, so nothing is taken back." | say
    continue
  fi
  if [[ "$service" != "$name" ]]; then application=$(get "$service") || continue; fi
  # The one before in Git may be a failed one too.
  good=$(jq -r --arg failed "$version" "[$passed | select(. != \$failed)] | last // empty" <<< "$application")
  if bash "$here/take-back.sh" "$service" "$version" "$good" 2>&1 | say; then code=0; fi
done
exit $code
