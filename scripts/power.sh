#!/usr/bin/env bash
# The cluster's power: power.sh on | off | status | settled
# Needs a login of the Azure CLI, RESOURCE_GROUP and CLUSTER. "status" prints one word: Running, Stopped or Changing.
# "settled" prints it once nothing is going on any more, and Changing only when that takes too long.
set -euo pipefail

: "${RESOURCE_GROUP:?}" "${CLUSTER:?}"
minutes=${POWER_MINUTES:-25}
pause() { sleep "${POWER_POLL_SECONDS:-15}"; }

# Sets power, and provisioning: how the last operation went, or which one is going on. Azure writes the target into power
# as soon as an operation starts, so power alone proves nothing. Both are empty when Azure gives no answer.
look() {
  local answer
  answer=$(az aks show --resource-group "$RESOURCE_GROUP" --name "$CLUSTER" \
    --query '[powerState.code, provisioningState]' --output tsv) || answer=
  read -r power provisioning <<< "$(tr '\n' ' ' <<< "$answer")" || true
}
over() { [[ "$provisioning" =~ ^(Succeeded|Failed|Canceled)$ ]]; }
word() {
  if ! over; then
    echo Changing
    return
  fi
  if [[ "$provisioning" != Succeeded ]]; then
    echo "::warning::Azure calls the cluster $power, but its last operation has not succeeded ($provisioning)" >&2
  fi
  echo "$power"
}

become() { # the power to reach, the command of "az aks" that leads there
  local until=$((SECONDS + minutes * 60)) asked=0 moved=yes rounds=0
  while true; do
    look
    if [[ "$power" == "$1" && "$provisioning" == Succeeded ]]; then
      echo "The cluster is $1 after $((SECONDS / 60)) min $((SECONDS % 60)) s."
      return
    fi
    if [[ -n "$provisioning" ]] && ! over; then
      moved=yes
    elif over; then
      rounds=$((rounds + 1))
      # Also after an upgrade that has failed, and then one more start changes nothing. Whether the cluster answers shows
      # in the next step. A stop has no such next step, so there only "Succeeded" counts.
      if [[ "$1 $power" == "Running Running" ]] && ((asked > 0)) && { [[ $moved == yes ]] || ((rounds > 12)); }; then
        word > /dev/null
        return
      fi
      # More than once: Azure may accept it, fail later and leave the cluster as it was.
      if [[ $moved == yes ]] && ((asked < 3)); then
        echo "The cluster is $power ($provisioning); asking for $2."
        asked=$((asked + 1)) moved=no rounds=0
        # Not waited for here: following the operation takes a right that the role for start and stop does not have.
        if ! az aks "$2" --resource-group "$RESOURCE_GROUP" --name "$CLUSTER" --no-wait; then
          if [[ "$1 $power" == "Running Running" ]]; then
            rounds=13
          elif ((asked < 3)); then
            # Refused, or the answer was lost. Either way one try is too few for a stop: the cluster would cost money all night.
            echo "Azure did not take that; once more in a moment." >&2
            moved=yes
            for ((i = 0; i < asked * 3; i++)); do pause; done
          else
            exit 1
          fi
        fi
      fi
    fi
    if ((SECONDS >= until)); then
      echo "::error::the cluster is still ${power:-without an answer} (${provisioning:-unknown}) after $minutes minutes. After a stop Azure wants 15 to 30 minutes before the next start: try again later. Until a stop has succeeded, the nodes may cost money: look into the Azure portal." >&2
      exit 1
    fi
    pause
  done
}

case ${1:-} in
  on) become Running start ;;
  off) become Stopped stop ;;
  status)
    look
    word
    ;;
  settled)
    until=$((SECONDS + minutes * 60))
    look
    while ! over && ((SECONDS < until)); do
      pause
      look
    done
    word
    ;;
  *)
    echo "usage: power.sh on | off | status | settled" >&2
    exit 64
    ;;
esac
