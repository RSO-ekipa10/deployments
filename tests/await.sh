#!/usr/bin/env bash
# Tries scripts/await.sh with settings in apps/values.yaml, against a cluster that is only a file. Most of the time no service
# has any, so nothing else would notice that one with settings is never called ready.
# Needs helm 4, yq 4 and jq.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir "$work/bin"
cat > "$work/bin/kubectl" << 'END'
#!/usr/bin/env bash
case "$*" in
  *" annotate application "*) ;;
  *" get application --output json") cat "$FAKE" ;;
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

# Each looks twice with five seconds in between, so all at once.
pids=()
try 0 "without settings" '{}' '{}' & pids+=("$!")
try 0 "a number, a yes and an empty text" '{"settings": {"a": 2, "b": true, "c": ""}}' '{"settings": {"a": 2, "b": true, "c": ""}}' & pids+=("$!")
try 2 "a setting that Argo CD has not seen yet" '{"settings": {"b": true}}' '{}' & pids+=("$!")
try 2 "the value before" '{"settings": {"b": false}}' '{"settings": {"b": true}}' & pids+=("$!")
failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
exit "$failed"
