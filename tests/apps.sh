#!/usr/bin/env bash
# What the chart in apps/ must never lose, since a green check would not say so: the data stays when somebody makes a mistake
# here, and a service may do no more than its part.
# Needs helm 4, yq 4 and jq.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0
cp -r "$root/apps" "$work/apps"

render() { helm template apps "$work/apps" --namespace argocd "$@" 2> "$work/error" | yq ea -o json -I 0 '[select(. != null)]'; }
rendered=$(render)

is() { # <what> <expected> <a jq expression on all objects>
  local got
  got=$(jq -c "$3" <<< "$rendered")
  if [[ "$got" == "$2" ]]; then
    echo "ok  $1"
  else
    echo "::error::$1: $got and not $2"
    failed=1
  fi
}
application() { echo "(.[] | select(.kind == \"Application\" and .metadata.name == \"$1\"))"; }
for name in database broker observability; do
  is "$name keeps its objects when it is gone from here" '[null,true,true]' \
    "$(application $name) | [.metadata.finalizers, (.spec.syncPolicy.syncOptions | index(\"Prune=false\") != null, index(\"Delete=false\") != null)]"
done
is "a service without data goes with everything" '["resources-finalizer.argocd.argoproj.io"]' "$(application tenants) | .metadata.finalizers"
is "no namespace is pruned or deleted" true \
  '[.[] | select(.kind == "Namespace") | .metadata.annotations["argocd.argoproj.io/sync-options"] | contains("Prune=false") and contains("Delete=false")] | length > 2 and all'
is "prod admits only Pods without privileges" '"restricted"' \
  '.[] | select(.kind == "Namespace" and .metadata.name == "prod") | .metadata.labels["pod-security.kubernetes.io/enforce"]'
is "a service may make nothing for the whole cluster" '[]' \
  '.[] | select(.kind == "AppProject" and .metadata.name == "services") | .spec.clusterResourceWhitelist // []'
is "only what says so is in the project that may" '["observability"]' \
  '[.[] | select(.kind == "Application" and .spec.project == "platform" and (.spec.source.path == "helm")) | .metadata.name]'

refused() { # <what> <what the error says> <argument of helm>...
  local what=$1 says=$2
  shift 2
  if render "$@" > /dev/null; then
    echo "::error::$what was accepted"
    failed=1
  elif ! grep -q -- "$says" "$work/error"; then
    echo "::error::$what was refused for another reason: $(cat "$work/error")"
    failed=1
  else
    echo "ok  refused: $what"
  fi
}
refused "a misspelled key of a service" "payments: there is no setting flag" --set-json 'services.payments={"flag": {"deposits": "off"}}'
refused "a misspelled protection of the data" "database: there is no setting keepData" --set-json 'services.database={"keepData": true}'
: > "$work/apps/versions/web.yaml"
refused "an empty version file, which is not the same as none" "versions/web.yaml: revision must be a full commit SHA"

exit "$failed"
