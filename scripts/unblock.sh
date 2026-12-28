#!/usr/bin/env bash
# Lets a StatefulSet go back to the version before. It replaces its Pods one by one and waits for each to get ready, a broken
# one included, so it never applies the old template by itself; Kubernetes calls this a forced rollback and leaves it to a
# person. The database is one such Pod, and everything is down until it is back.
#   unblock.sh <service> <namespace>
# Called after the version before is on main, and beside every "rollout", since a person's change and its revert end the same
# way. Deletes a Pod only when it is not ready and Argo CD has brought the other template in already. The disk stays. Ends
# when nothing is stuck any more, after five minutes at the latest.
set -euo pipefail

service=$1 namespace=$2
end=$((SECONDS + ${UNBLOCK_SECONDS:-300}))
get() { kubectl get "$1" --namespace "$namespace" --selector "app.kubernetes.io/instance=$service" --output json; }

while true; do
  if sets=$(get statefulset) && pods=$(get pod); then
    if jq -e '[.items[] | select((.status.readyReplicas // 0) < .spec.replicas)] | length == 0' <<< "$sets" > /dev/null; then exit 0; fi
    stuck=$(jq -r --argjson sets "$sets" '
      ($sets.items | map(select(.status.observedGeneration == .metadata.generation)
        | {key: .metadata.name, value: .status.updateRevision}) | from_entries) as $wanted
      | .items[]
      | select(.metadata.deletionTimestamp == null)
      | select(any(.status.conditions[]?; .type == "Ready" and .status == "True") | not)
      | (.metadata.ownerReferences[]? | select(.kind == "StatefulSet") | $wanted[.name]) as $revision
      | select($revision != null and .metadata.labels["controller-revision-hash"] != $revision)
      | .metadata.name' <<< "$pods")
    for pod in $stuck; do
      echo "$pod never got ready and holds up the version before: it goes"
      kubectl delete pod "$pod" --namespace "$namespace" --wait=false || true
    done
  fi
  if ((SECONDS >= end)); then
    echo "::warning::$service: a Pod of its StatefulSet is still not ready, look at it by hand"
    exit 0
  fi
  sleep "${UNBLOCK_PAUSE:-10}"
done
