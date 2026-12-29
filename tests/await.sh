#!/usr/bin/env bash
# Tries scripts/await.sh against a cluster that is only a file: what counts as running, as failed and as neither, and when
# Argo CD is asked for something. Also with settings in apps/values.yaml: most of the time no service has any, so nothing
# else would notice that one with settings is never called ready.
# Needs helm 4, yq 4 and jq.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir "$work/bin"
cat > "$work/bin/kubectl" << 'END'
#!/usr/bin/env bash
case "$*" in
  *" annotate application "*) echo refresh >> "$FAKE.asked"; [[ -e "$FAKE" ]] ;;
  *" get application --output json") cat "$FAKE" ;;
  "get application audit "*) jq '.items[] | select(.metadata.name == "audit")' "$FAKE" ;;
  "patch application audit "*) echo sync >> "$FAKE.asked" ;;
  *) echo "not expected: kubectl $*" >&2; exit 1 ;;
esac
END
chmod +x "$work/bin/kubectl"

# The application of audit with these settings, as JSON.
audit() {
  helm template apps "$root/apps" --namespace argocd --set-json "services.audit=$1" |
    yq ea -o json -I 0 'select(.kind == "Application" and .metadata.name == "audit")'
}

# try <0 ready or 2 not ready> <what> <settings asked for> <settings that Argo CD has brought in>
try() {
  local folder code=0
  folder=$(mktemp -d "$work/XXXX")
  # Go writes neither false nor "" into the copies (omitempty).
  jq -n --argjson asked "$(audit "$3")" --argjson there "$(audit "$4")" '
    ($there.spec.source | .helm.parameters |= map(with_entries(select(.value != false and .value != "")))) as $copy
    | {items: [$asked + {status: {
        sync: {status: "Synced", comparedTo: {source: $copy}}, health: {status: "Healthy"},
        operationState: {phase: "Succeeded", operation: {sync: {}}, syncResult: {source: $copy}},
        history: [{source: $copy, deployedAt: "2026-01-01T00:00:00Z"}]}}]}' > "$folder/applications.json"
  PATH="$work/bin:$PATH" FAKE=$folder/applications.json bash "$root/scripts/await.sh" 4 audit > "$folder/output" 2>&1 || code=$?
  if [[ "$code" == "$1" ]]; then
    echo "$code  $2"
  else
    echo "::error::$2: expected $1, got $code: $(cat "$folder/output")"
    return 1
  fi
}

# state <exit code> <what Argo CD is asked for> <what> <change to a healthy application, in jq> [await.sh's way to look]
state() {
  local folder code=0 asked
  folder=$(mktemp -d "$work/XXXX")
  if [[ -n "$4" ]]; then
    jq -n --argjson audit "$(audit '{}')" '($audit | .spec.source as $source | .status = {
        sync: {status: "Synced", comparedTo: {source: $source}}, health: {status: "Healthy"},
        operationState: {phase: "Succeeded", operation: {sync: {}}, syncResult: {source: $source}},
        history: [{source: $source, deployedAt: "2026-01-01T00:00:00Z"}]}) as $healthy
      | {items: [($healthy | .metadata.name = "apps"), ($healthy | '"$4"')]}' > "$folder/applications.json"
  fi
  PATH="$work/bin:$PATH" FAKE=$folder/applications.json bash "$root/scripts/await.sh" 4 "${5:-audit}" > "$folder/output" 2>&1 || code=$?
  asked=$(cat "$folder/applications.json.asked" 2> /dev/null | sort -u | paste -sd ' ') || true
  if [[ "$code ${asked:-nothing}" == "$1 $2" ]]; then
    echo "$code  $3"
  else
    echo "::error::$3: expected $1 and $2, got $code and ${asked:-nothing}: $(cat "$folder/output")"
    return 1
  fi
}

# Each looks twice with five seconds in between, so all at once.
pids=()
try 0 "without settings" '{}' '{}' & pids+=("$!")
try 0 "a number, a yes and an empty text" '{"settings": {"a": 2, "b": true, "c": ""}}' '{"settings": {"a": 2, "b": true, "c": ""}}' & pids+=("$!")
try 2 "a setting that Argo CD has not seen yet" '{"settings": {"b": true}}' '{}' & pids+=("$!")
try 2 "the value before" '{"settings": {"b": false}}' '{"settings": {"b": true}}' & pids+=("$!")
failure='.status.operationState |= (.phase = "Failed" | .message = "the smoke test has failed")'
problem='.status.conditions = [{type: "ComparisonError", message: "MESSAGE"}]'
unproved='.status.history = []'
state 0 refresh "everything as it should be" . & pids+=("$!")
state 1 refresh "a smoke test that has failed" "$failure" & pids+=("$!")
state 2 refresh "a Pod that is not ready" '.status.health.status = "Progressing"' & pids+=("$!")
state 2 refresh "an object that is not as asked" '.status.sync.status = "OutOfSync" | .status.resources = [{status: "OutOfSync"}]' & pids+=("$!")
state 2 refresh "another version than the one here" '(.. | objects | select(has("targetRevision")) | .targetRevision) = "0000000"' & pids+=("$!")
state 2 "refresh sync" "a version whose smoke test has never run" "$unproved" & pids+=("$!")
state 0 refresh "a failed repair of one object after a whole sync" "$failure | .status.operationState.operation.sync.resources = [{}]" & pids+=("$!")
state 1 refresh "a chart that cannot be rendered" "${problem/MESSAGE/template: audit: nil pointer}" & pids+=("$!")
state 2 refresh "a registry that does not answer" "${problem/MESSAGE/dial tcp: i\/o timeout}" & pids+=("$!")
state 3 refresh "a cluster that does not answer" "" & pids+=("$!")
state 1 "refresh sync" "all of them, one has failed: it gets another try" "$failure" --all & pids+=("$!")
state 0 nothing "a look at all of them" . --look & pids+=("$!")
state 1 nothing "a look at one that has failed asks for nothing" "$failure" --look & pids+=("$!")
state 2 nothing "a look at one that was never tried asks for nothing" "$unproved" --look & pids+=("$!")
failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
exit "$failed"
