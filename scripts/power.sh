#!/usr/bin/env bash
# The cluster's power: power.sh status
# Needs a login of the Azure CLI, RESOURCE_GROUP and CLUSTER. "status" prints one word: Running, Stopped or Changing.
set -euo pipefail

: "${RESOURCE_GROUP:?}" "${CLUSTER:?}"

status() {
  local power provisioning
  read -r power provisioning < <(
    az aks show --resource-group "$RESOURCE_GROUP" --name "$CLUSTER" \
      --query '[powerState.code, provisioningState]' --output tsv | tr '\n' ' '
    echo
  )
  if [[ "$provisioning" == Succeeded || "$provisioning" == Failed ]]; then
    echo "$power"
  else
    echo Changing
  fi
}

case ${1:-} in
  status) status ;;
  *)
    echo "usage: power.sh status" >&2
    exit 64
    ;;
esac
