#!/usr/bin/env bash
# Installs Argo CD into the cluster of the current context, or brings it to the version and values that stand here, and
# then makes the root application. A second run changes nothing.
set -euo pipefail

version=10.20.13 # Argo CD v3.6.7
sha256=189bfb67c3868610b188177e3d0d3849ffcf0241c390aef504a2609f4f3e9c9c
minutes=10

here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# A run cancelled in the middle leaves a release that Helm calls "pending" and never touches again. Only the record of it
# goes: what is installed stays, and Helm takes it over below. A younger one may belong to a run that is still at work.
pending=$(kubectl get secret --namespace argocd --selector owner=helm,name=argocd --output json \
  | jq -r '.items[] | select(.metadata.labels.status // "" | startswith("pending-")) | "\(.metadata.name) \(now - (.metadata.creationTimestamp | fromdateiso8601) | floor)"')
while read -r record age; do
  if [[ -z "$record" ]]; then continue; fi
  if ((age < (minutes + 1) * 60)); then
    echo "::error::another run is installing Argo CD, or was cancelled at it $((age / 60)) minutes ago: try again in $((minutes + 1 - age / 60)) minutes" >&2
    exit 1
  fi
  echo "Argo CD: an installation was cut off, its record $record goes"
  kubectl delete secret "$record" --namespace argocd
done <<< "$pending"

helm pull argo-cd --repo https://argoproj.github.io/argo-helm --version "$version" -d "$work"
echo "$sha256  $work/argo-cd-$version.tgz" | sha256sum -c - > /dev/null
helm upgrade --install argocd "$work/argo-cd-$version.tgz" --namespace argocd --create-namespace \
  --values "$here/values.yaml" --wait --timeout "${minutes}m" > /dev/null
echo "Argo CD: chart $version is installed"

kubectl apply -f "${ROOT_APPLICATION:-$here/root.yaml}"
