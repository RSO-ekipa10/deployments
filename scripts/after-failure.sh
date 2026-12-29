#!/usr/bin/env bash
# Says why versions have failed, and writes the ones before them back (ADR-048).
#   GH_TOKEN=... after-failure.sh <application>:<version>...
# The arguments are the lines await.sh writes into AWAIT_FAILED. OUTSIDE=yes: the versions run in the cluster, but the public
# address does not answer as it should since they came in. Needs a checkout with its history, and GITHUB_REPOSITORY.
# Exit code: 0 when a version was taken back, 1 when none was.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
code=1
say() { tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"; }
get() {
  local attempt
  for attempt in 1 2 3 4 5; do
    if kubectl get application "$1" --namespace argocd --output json; then return; fi
    sleep $((attempt * ${AFTER_FAILURE_PAUSE:-2}))
  done
  echo "The cluster gives no answer about $1, so nothing is taken back." | say >&2
  return 1
}
# A canary that has failed stays until the next sync. Argo CD says only that its time was over; its judge knows why.
canary() {
  local namespace
  namespace=$(jq -r '.spec.destination.namespace' <<< "$2")
  kubectl get deployment "$1-canary" --namespace "$namespace" > /dev/null 2>&1 || return 0
  echo "The canary has failed, so the version before still has all users. Its judge:"
  echo '```'
  kubectl logs "deployment/$1-canary" --namespace "$namespace" --container judge --tail=8 2>&1 | cut -c1-300
  kubectl get pods --namespace "$namespace" --selector "app.kubernetes.io/instance=$1,track=canary" --no-headers
  echo '```'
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
  canary "$name" "$application" | say || true
  # The values of these two are in the repository gateway and come with its version.
  service=$name
  case $name in traefik | cert-manager) service=gateway ;; esac
  # Only what a pipeline has released: a change by a person, or a version taken back already, is for a person.
  if [[ "$(git log -1 --format=%s -- "apps/versions/$service.yaml")" != "Release $service "* ]]; then
    echo "No pipeline has released this, so nothing is taken back." | say
    continue
  fi
  if [[ "${OUTSIDE:-}" == yes ]]; then
    echo "It passed its smoke test in the cluster, and nobody gets in from outside." | say
  elif jq -e --arg version "$version" "[$passed] | index(\$version) != null" <<< "$application" > /dev/null; then
    echo "Commit ${version:0:7} has worked before. The cause is a neighbour, a parameter or a change in this repository, so nothing is taken back." | say
    continue
  fi
  if [[ "$service" != "$name" ]]; then application=$(get "$service") || continue; fi
  # The one before in Git may be a failed one too.
  good=$(jq -r --arg failed "$version" "[$passed | select(. != \$failed)] | last // empty" <<< "$application")
  if bash "$here/take-back.sh" "$service" "$version" "$good" 2>&1 | say; then
    code=0
    bash "$here/unblock.sh" "$service" "$(jq -r '.spec.destination.namespace' <<< "$application")" 2>&1 | say || true
  fi
done
exit $code
