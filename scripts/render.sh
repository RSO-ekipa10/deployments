#!/usr/bin/env bash
# Renders what Argo CD will render, without a cluster: the chart apps, then every application in it with its parameters.
#   render.sh <folder for the result>
# One file per application. Needs git, helm 4, yq 4 and kubectl (for kustomize).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
out=$1
mkdir -p "$out"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# A repository at one commit; the folder is printed.
checkout() {
  local folder
  folder=$work/$(echo "$1-$2" | tr -c 'A-Za-z0-9\n' _)
  if [[ ! -d "$folder" ]]; then
    git init --quiet "$folder"
    git -C "$folder" fetch --quiet --depth 1 "$1" "$2"
    git -C "$folder" checkout --quiet FETCH_HEAD
  fi
  echo "$folder"
}

helm lint "$root/apps" --quiet
helm template apps "$root/apps" --namespace argocd > "$out/apps.yaml"

yq ea -o json -I 0 'select(.kind == "Application")' "$out/apps.yaml" > "$work/applications"
while IFS= read -r application; do
  field() { jq -r "$1 // empty" <<< "$application"; }
  name=$(field .metadata.name)
  namespace=$(field .spec.destination.namespace)
  # The source that is installed; a second one only lends its values files.
  source=$(jq -c 'if .spec.sources then .spec.sources[] | select(.ref | not) else .spec.source end' <<< "$application")
  repository=$(jq -r .repoURL <<< "$source")
  revision=$(jq -r .targetRevision <<< "$source")
  arguments=()
  if [[ $(jq -r '.chart // empty' <<< "$source") ]]; then
    chart=(--repo "$repository" --version "$revision" "$(jq -r .chart <<< "$source")")
    if [[ $(field .spec.sources) ]]; then
      lender=$(checkout "$(field '.spec.sources[] | select(.ref) | .repoURL')" "$(field '.spec.sources[] | select(.ref) | .targetRevision')")
      while IFS= read -r file; do arguments+=(--values "$lender/${file#*/}"); done < <(jq -r '.helm.valueFiles[]?' <<< "$source")
    fi
  else
    folder=$(checkout "$repository" "$revision")/$(jq -r .path <<< "$source")
    chart=("$folder")
    if [[ ! -e "$folder/Chart.yaml" ]]; then
      if [[ -e "$folder/kustomization.yaml" ]]; then kubectl kustomize "$folder" > "$out/$name.yaml"; else cat "$folder"/*.yaml > "$out/$name.yaml"; fi
      echo "rendered $name"
      continue
    fi
    while IFS= read -r file; do arguments+=(--values "$folder/$file"); done < <(jq -r '.helm.valueFiles[]?' <<< "$source")
  fi
  if jq -e .helm.valuesObject <<< "$source" > "$work/values.json"; then arguments+=(--values "$work/values.json"); fi
  while IFS= read -r flag && IFS= read -r parameter; do
    # Helm splits a value at a comma.
    arguments+=("$flag" "${parameter//,/\\,}")
  done < <(jq -r '.helm.parameters[]? | (if .forceString then "--set-string" else "--set" end), .name + "=" + .value' <<< "$source")
  helm template "$(jq -r .helm.releaseName <<< "$source")" "${chart[@]}" --namespace "$namespace" --include-crds "${arguments[@]}" > "$out/$name.yaml"
  echo "rendered $name"
done < "$work/applications"
