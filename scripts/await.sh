#!/usr/bin/env bash
# Waits until applications run what this checkout says, their smoke tests included.
#   await.sh <seconds> <application>...
#   await.sh <seconds> --all        every application in the cluster, at whatever version Git has by now. A failure is tried
#                                   again until the time is over, since a neighbour may just be slower
#   await.sh <seconds> --start      the same after a start of the cluster: every smoke test runs once more, also of what has
#                                   not changed
#   await.sh <seconds> --look       every application too, but asks Argo CD for nothing: a sync asked for here would hide a
#                                   failure from a "rollout" that waits for the same version
# Exit code: 0 all of them run; 1 a version has failed; 2 the time is over; 3 the cluster gives no answer.
# AWAIT_FAILED=<file> gets a line "<application>:<version>" for each that has failed.
set -euo pipefail

limit=$1
shift
root=$(cd "$(dirname "$0")/.." && pwd)
all=no look=no since=
case $1 in
  --all) all=yes ;;
  --look) all=yes look=yes ;;
  --start) all=yes since=$(date -u +%Y-%m-%dT%H:%M:%SZ) ;;
esac
argocd() { kubectl --namespace argocd "$@"; }
no_answer() {
  echo "::error::the cluster gives no answer, so nothing is known about the version" >&2
  exit 3
}
report() { if [[ -n "${AWAIT_FAILED:-}" ]]; then echo "$1" >> "$AWAIT_FAILED"; fi; }

# "comparedTo" and "syncResult" name the sources they are about; "Healthy" speaks of the new version only once the first
# is the one asked for. "stale" is a version that no whole sync has brought in, so its smoke test has not run: Argo CD
# does nothing by itself when only the test has changed, or after its last try has failed. The history has whole syncs
# only. The last operation may also be a repair of single objects, which proves nothing and fails without a new version.
# shellcheck disable=SC2016 # the names with $ are jq's
state_of='
  # In its copies Argo CD leaves out what is false or empty, for example "forceString" of a setting that is no text.
  def sources: [if .sources then .sources[] else .source end | del(.. | select(. == false or . == ""))];
  def revisions: [sources[] | .targetRevision?];
  # A Git server or a registry that does not answer says nothing about the version. Whole phrases: a broken chart may
  # well be about "timeoutSeconds" or "maxUnavailable".
  def network: test("dial tcp|i/o timeout|Client\\.Timeout|timed out|context deadline exceeded|connection (refused|reset|error)|no such host|could not resolve host|unable to access|code = Unavailable|service unavailable|TLS handshake|\": EOF|too many requests|rate limit|returned error: (429|5[0-9][0-9])"; "i");
  (.spec | sources) as $asked
  | (.status.operationState // {}) as $last
  | (($last.syncResult // {}) | sources) as $done
  | ($last.operation.sync.resources // [] | length > 0) as $repair
  | ([.status.history[]?] | last // {}) as $whole
  | [.status.conditions // [] | .[] | select(.type | endswith("Error"))] as $problems
  | ($problems[0] | if . == null then null
      elif (.type == "ComparisonError" or .type == "InvalidSpecError") and (.message | network | not) then "refused \(.message)"
      else "waiting \(.message)" end) as $problem
  | .status.sync.status as $sync | .status.health.status as $health
  # What a chart no longer has stays there in an application that keeps its objects ("Prune=false"), and Argo CD calls the
  # whole application "OutOfSync" from then on.
  | [.status.resources[]? | select(.status == "OutOfSync")] as $other
  | ($sync == "OutOfSync" and ($other | length) > 0 and all($other[]; .requiresPruning == true)
      and ((.spec.syncPolicy.syncOptions // []) | index("Prune=false")) != null) as $kept
  | (if .operation then "waiting for the sync asked for" else "stale" end) as $stale
  | if .metadata.annotations["argocd.argoproj.io/refresh"] then "waiting Argo CD is looking again"
    elif (.status.sync.comparedTo // {} | sources) != $asked then $problem // "waiting Argo CD has not looked yet"
    elif ($last.phase == "Failed" or $last.phase == "Error") and $done == $asked and ($repair | not) then "failed \($last.message // "no reason given")"
    elif $problem then $problem
    elif ($sync == "Synced" or $kept) and $health == "Healthy" and ($repair or $last.phase == "Succeeded") then
      if ($whole | revisions) != (.spec | revisions) or ($whole.deployedAt // "") < $since then $stale
      elif $kept then "ready, and keeps what its chart no longer has: \([$other[] | "\(.kind)/\(.name)"] | join(", "))"
      else "ready" end
    elif $sync == "Synced" and ($last.phase == null or $last.phase == "Failed" or $last.phase == "Error") then $stale
    else "waiting \($sync), \($health), last sync \($last.phase // "none"): \($last.message // "-")"
    end'
# The commit that a pipeline has released; Traefik and cert-manager have it as the source of their values.
version_of='.spec | if .sources then (.sources[] | select(.ref) | .targetRevision) else .source.targetRevision end'

# The commit an application has to be at, empty when this repository has no version file for it.
wanted() { sed -n 's/^revision: *"\{0,1\}\([0-9a-f]*\).*/\1/p' "$root/apps/versions/$1.yaml" 2> /dev/null || true; }

started=$SECONDS
declare -A seen=() tried=() # the last state of each application, and the version of it that has failed
calm=0
silent=0
# Argo CD asks Git once a minute; this makes it ask now. It takes the annotation away once it has looked: right after a
# start of the cluster its "Healthy" is still the one from before the stop.
if [[ $look == no ]]; then
  argocd annotate application --all argocd.argoproj.io/refresh=normal --overwrite > /dev/null || no_answer
fi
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
    version=
    if [[ -z "$application" ]]; then
      state="waiting not there yet"
    else
      version=$(jq -r "$version_of" <<< "$application")
      state=$(jq -r --arg since "$since" "$state_of" <<< "$application")
    fi
    if [[ $all == no && -n "$version" ]] && revision=$(wanted "$name") && [[ -n "$revision" && "$version" != "$revision" ]]; then
      state="waiting for version ${revision:0:7}"
    fi
    if [[ "$state" == failed* || "$state" == refused* ]]; then tried[$name]=$version; fi
    if [[ "$state" == ready* || "${tried[$name]:-}" != "$version" ]]; then unset "tried[$name]"; fi
    # Argo CD never tries a version again by itself once its try has failed.
    if [[ $all == yes && $look == no && "$state" == failed* ]]; then
      printf '%4d s  %-16s %s\n' $((SECONDS - started)) "$name" "${state:0:300}"
      state=stale
    fi
    if [[ $look == yes && "$state" == stale ]]; then
      state="waiting no whole sync has brought this version in, so its smoke test has not run"
    elif [[ "$state" == stale ]]; then
      bash "$root/scripts/sync.sh" "$name" await || echo "$name: asking for a sync did not work, once more in a moment"
      state="waiting asked for one more sync"
    fi
    if [[ "${seen[$name]:-}" != "$state" ]]; then
      printf '%4d s  %-16s %s\n' $((SECONDS - started)) "$name" "${state:0:300}"
      seen[$name]=$state
    fi
    case $state in
      ready*) ;;
      failed*)
        waiting=1
        if [[ $look == no ]]; then
          report "$name:$version"
          exit 1
        fi
        ;;
      *) waiting=1 ;;
    esac
  done
  # Twice in a row: when everything starts together, a service may be up and fall again over a neighbour that is not.
  if ((waiting == 0)); then calm=$((calm + 1)); else calm=0; fi
  if ((calm == 2)); then exit 0; fi
  if ((SECONDS - started >= limit)); then
    echo "not ready after $limit seconds" >&2
    if ((${#tried[@]} == 0)); then exit 2; fi
    for name in "${!tried[@]}"; do report "$name:${tried[$name]}"; done
    exit 1
  fi
  sleep 5
done
