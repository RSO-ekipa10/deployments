#!/usr/bin/env bash
# Asks Argo CD for one more sync of an application, with the options and the retries it uses when it syncs by itself.
#   sync.sh <application> <who asks>
set -euo pipefail

application=$(kubectl get application "$1" --namespace argocd --output json)
operation=$(jq -c --arg who "$2" '.spec.syncPolicy as $policy | {operation: {
  initiatedBy: {username: $who}, retry: $policy.retry,
  sync: {prune: $policy.automated.prune, syncOptions: $policy.syncOptions}}}' <<< "$application")
kubectl patch application "$1" --namespace argocd --type merge --patch "$operation" > /dev/null
