#!/usr/bin/env bash
# Installs Argo CD into the cluster of the current context, or brings it to the version and values that stand here, and
# then makes the root application. A second run changes nothing.
set -euo pipefail

version=10.20.13 # Argo CD v3.6.7
sha256=189bfb67c3868610b188177e3d0d3849ffcf0241c390aef504a2609f4f3e9c9c

here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

helm pull argo-cd --repo https://argoproj.github.io/argo-helm --version "$version" -d "$work"
echo "$sha256  $work/argo-cd-$version.tgz" | sha256sum -c - > /dev/null
helm upgrade --install argocd "$work/argo-cd-$version.tgz" --namespace argocd --create-namespace \
  --values "$here/values.yaml" --wait --timeout 10m > /dev/null
echo "Argo CD: chart $version is installed"

kubectl apply -f "${ROOT_APPLICATION:-$here/root.yaml}"
