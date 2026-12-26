#!/usr/bin/env bash
# Whether every blue/green update tries the new version before it gets users (ADR-074). A mistake here shows nowhere: the
# update passes, only the test has not run, or both versions answer.
#   blue-green.sh <folder that render.sh has filled>
# Needs yq 4 and jq.
set -euo pipefail

rendered=$1
failed=0
bad() {
  echo "::error::$1"
  failed=1
}
hash=/spec/selector/rollouts-pod-template-hash

for file in "$rendered"/*.yaml; do
  objects=$(yq ea -o json -I 0 '[select(. != null)]' "$file")
  name=$(basename "$file" .yaml)
  while IFS= read -r rollout; do
    get() { jq -r "$1 // empty" <<< "$rollout"; }
    this="$name: Rollout $(get .metadata.name)"
    before=$failed
    # Without this Argo CD takes out of the Service which version has the users.
    yq ea -o json -I 0 'select(.kind == "Application")' "$rendered/apps.yaml" | jq -es --arg name "$name" --arg hash "$hash" '
      .[] | select(.metadata.name == $name)
      | any(.spec.ignoreDifferences[]?; .kind == "Service" and (.jsonPointers // [] | index($hash)))
        and (.spec.syncPolicy.syncOptions | index("RespectIgnoreDifferences=true"))' > /dev/null \
      || bad "$this: its application does not leave $hash alone"

    active=$(get .spec.strategy.blueGreen.activeService)
    preview=$(get .spec.strategy.blueGreen.previewService)
    if [[ -z "$active" || -z "$preview" || "$active" == "$preview" ]]; then
      bad "$this: needs an activeService and another previewService"
      continue
    fi
    for service in "$active" "$preview"; do
      jq -e --arg service "$service" --argjson pods "$(get .spec.selector.matchLabels)" \
        'any(.[]; .kind == "Service" and .metadata.name == $service and .spec.selector == $pods)' <<< "$objects" > /dev/null \
        || bad "$this: no Service $service that selects its Pods"
    done

    templates=$(jq -r '.spec.strategy.blueGreen.prePromotionAnalysis.templates[]?.templateName' <<< "$rollout")
    if [[ -z "$templates" ]]; then bad "$this: no prePromotionAnalysis, so nothing is tried before the switch"; fi
    for template in $templates; do
      # The name of the active Service is the beginning of the other one, so the whole host counts.
      asked=$(jq -r --arg template "$template" '.[] | select(.kind == "AnalysisTemplate" and .metadata.name == $template) | .spec.metrics | tojson' <<< "$objects" \
        | grep -oE 'https?://[a-z0-9.-]+' | sed 's|.*//||; s|\..*||' | sort -u)
      if [[ "$asked" != "$preview" ]]; then bad "$this: the analysis $template asks ${asked:-nothing} and not $preview"; fi
    done
    # The controller marks a version that failed its test. Kept in the history, that mark stops the time limit of the next
    # one: it waits without end, and the controller looks at it hundreds of times a second (argo-rollouts #4971).
    if [[ "$(get .spec.revisionHistoryLimit)" != 0 ]]; then bad "$this: revisionHistoryLimit has to be 0"; fi
    if [[ $failed == "$before" ]]; then echo "$this: $preview is tried, then $active moves"; fi
  done < <(jq -c '.[] | select(.kind == "Rollout")' <<< "$objects")
done
exit "$failed"
