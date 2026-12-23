#!/usr/bin/env bash
# The cluster's power: power.sh on | off | status
# Needs a login of the Azure CLI, RESOURCE_GROUP and CLUSTER. "status" prints one word: Running, Stopped or Changing.
set -euo pipefail

: "${RESOURCE_GROUP:?}" "${CLUSTER:?}"
minutes=${POWER_MINUTES:-25}

status() {
  local power provisioning
  read -r power provisioning < <(
    az aks show --resource-group "$RESOURCE_GROUP" --name "$CLUSTER" \
      --query '[powerState.code, provisioningState]' --output tsv | tr '\n' ' '
    echo
  )
  if [[ "$provisioning" == Failed ]]; then
    # A start or a stop that has failed can be asked for again.
    echo "$power"
  elif [[ "$provisioning" == Succeeded ]]; then
    echo "$power"
  else
    echo Changing
  fi
}

become() { # the state to reach, the command of "az aks" that leads there
  local now until=$((SECONDS + minutes * 60)) asked=0 moved=yes
  while true; do
    now=$(status)
    if [[ "$now" == "$1" ]]; then
      echo "The cluster is $1 after $((SECONDS / 60)) min $((SECONDS % 60)) s."
      return
    fi
    if [[ "$now" == Changing ]]; then
      moved=yes
    elif [[ "$moved" == yes ]] && ((asked < 3)); then
      # More than once: Azure may accept it, fail later and leave the cluster as it was.
      echo "The cluster is $now; asking for $2."
      # Not waited for here: following the operation takes a right that the role for start and stop does not have.
      az aks "$2" --resource-group "$RESOURCE_GROUP" --name "$CLUSTER" --no-wait
      asked=$((asked + 1)) moved=no
    fi
    if ((SECONDS >= until)); then
      echo "::error::the cluster is still $now after $minutes minutes. After a stop Azure wants 15 to 30 minutes before the next start: try again later." >&2
      exit 1
    fi
    sleep "${POWER_POLL_SECONDS:-15}"
  done
}

case ${1:-} in
  on) become Running start ;;
  off) become Stopped stop ;;
  status) status ;;
  *)
    echo "usage: power.sh on | off | status" >&2
    exit 64
    ;;
esac
