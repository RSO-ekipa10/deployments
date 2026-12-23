#!/usr/bin/env bash
# Waits until applications run what this checkout says, their smoke tests included.
#   await.sh <seconds> <application>...
#   await.sh <seconds> --all        every application in the cluster, at whatever version Git has by now, for a start of
#                                   the cluster: a failure is tried again until the time is over, since a neighbour may
#                                   just be slower
# Exit code: 0 all of them run; 1 a version has failed; 2 the time is over; 3 the cluster gives no answer.
set -euo pipefail

limit=$1
shift
root=$(cd "$(dirname "$0")/.." && pwd)
all=no
if [[ "$1" == --all ]]; then all=yes; fi
argocd() { kubectl --namespace argocd "$@"; }
no_answer() {
  echo "::error::the cluster gives no answer, so nothing is known about the version" >&2
  exit 3
}

# "comparedTo" and "syncResult" name the sources they are about; "Healthy" speaks of the new version only once the first
# is the one asked for. Synced and Succeeded is enough then: a version that changes nothing in the cluster is not synced
# again.
# shellcheck disable=SC2016 # the names with $ are jq's
state_of='
  def sources: if .sources then .sources else [.source] end;
  (.spec | sources) as $asked
  | (.status.operationState // {}) as $last
  | (($last.syncResult // {}) | sources) as $done
  | [.status.conditions // [] | .[] | select(.type | endswith("Error")) | .message] as $problems
  | .status.sync.status as $sync | .status.health.status as $health
  | if .metadata.annotations["argocd.argoproj.io/refresh"] then "waiting Argo CD is looking again"
    elif (.status.sync.comparedTo // {} | sources) != $asked then "waiting \($problems[0] // "Argo CD has not looked yet")"
    elif ($last.phase == "Failed" or $last.phase == "Error") and $done == $asked then "failed \($last.message // "no reason given")"
    elif ($problems | length) > 0 then "waiting \($problems[0])"
    elif $last.phase == "Failed" or $last.phase == "Error" then
      if $sync == "Synced" then "stale" else "waiting \($last.message // "no reason given")" end
    elif $sync == "Synced" and $health == "Healthy" and $last.phase == "Succeeded" then "ready"
    elif $sync == "Synced" and $last.phase == null then "stale"
    else "waiting \($sync), \($health), last sync \($last.phase // "none"): \($last.message // "-")"
    end'

# The commit an application has to be at, empty when this repository has no version file for it.
wanted() { sed -n 's/^revision: *"\{0,1\}\([0-9a-f]*\).*/\1/p' "$root/apps/versions/$1.yaml" 2> /dev/null || true; }

started=$SECONDS
declare -A seen
calm=0
silent=0
# Argo CD asks Git once a minute; this makes it ask now. It takes the annotation away once it has looked: right after a
# start of the cluster its "Healthy" is still the one from before the stop.
argocd annotate application --all argocd.argoproj.io/refresh=normal --overwrite > /dev/null || no_answer
while true; do
  # All at once, so one lost request costs one round and not a version.
  if ! applications=$(argocd get application --output json); then
    silent=$((silent + 1))
    if ((silent == 6)); then no_answer; fi
    sleep 5
    continue
  fi
  silent=0
  names=("$@")
  # "apps" makes the others, and it is not ready before they are there.
  if [[ $all == yes ]]; then mapfile -t names < <(jq -r '["apps"] + [.items[].metadata.name] | unique[]' <<< "$applications"); fi
  waiting=0
  for name in "${names[@]}"; do
    application=$(jq -c --arg name "$name" '.items[] | select(.metadata.name == $name)' <<< "$applications")
    if [[ -z "$application" ]]; then
      state="waiting not there yet"
    elif [[ $all == no ]] && revision=$(wanted "$name") && [[ -n "$revision" && "$(jq -r .spec.source.targetRevision <<< "$application")" != "$revision" ]]; then
      state="waiting for version ${revision:0:7}"
    else
      state=$(jq -r "$state_of" <<< "$application")
    fi
    # Argo CD never tries a version again by itself once its try has failed.
    if [[ $all == yes && "$state" == failed* ]]; then
      printf '%4d s  %-16s %s\n' $((SECONDS - started)) "$name" "${state:0:300}"
      state=stale
    fi
    if [[ "$state" == stale ]]; then
      bash "$root/scripts/sync.sh" "$name" await || echo "$name: asking for a sync did not work, once more in a moment"
      state="waiting asked for one more sync"
    fi
    if [[ "${seen[$name]:-}" != "$state" ]]; then
      printf '%4d s  %-16s %s\n' $((SECONDS - started)) "$name" "${state:0:300}"
      seen[$name]=$state
    fi
    case $state in
      ready) ;;
      failed*) exit 1 ;;
      *) waiting=1 ;;
    esac
  done
  # Twice in a row: when everything starts together, a service may be up and fall again over a neighbour that is not.
  if ((waiting == 0)); then calm=$((calm + 1)); else calm=0; fi
  if ((calm == 2)); then exit 0; fi
  if ((SECONDS - started >= limit)); then
    echo "not ready after $limit seconds" >&2
    exit 2
  fi
  sleep 5
done
