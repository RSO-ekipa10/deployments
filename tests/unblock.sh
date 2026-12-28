#!/usr/bin/env bash
# Tries scripts/unblock.sh against a cluster that is only a few files: which Pod goes, and which must not.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# Each look at the sets takes the next line of "rounds": <template asked for> <template seen> <the Pod's template> <ready>
mkdir "$work/bin"
cat > "$work/bin/kubectl" << 'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "get statefulset")
    if [[ -e "$FAKE/looked" ]] && (($(wc -l < "$FAKE/rounds") > 1)); then sed -i 1d "$FAKE/rounds"; fi
    touch "$FAKE/looked"
    read -r asked seen pod ready < "$FAKE/rounds"
    if [[ "$asked" == none ]]; then echo '{"items": []}'; exit 0; fi
    jq -n --arg asked "$asked" --arg seen "$seen" --arg ready "$ready" '{items: [{metadata: {name: "postgres", generation: ($asked | length)},
      spec: {replicas: 1}, status: {observedGeneration: ($seen | length), updateRevision: $seen, readyReplicas: (if $ready == "yes" then 1 else null end)}}]}' ;;
  "get pod")
    read -r asked seen pod ready < "$FAKE/rounds"
    jq -n --arg pod "$pod" --arg ready "$ready" '{items: [
      {metadata: {name: "postgres-0", labels: {"controller-revision-hash": $pod}, ownerReferences: [{kind: "StatefulSet", name: "postgres"}]},
       status: {conditions: [{type: "Ready", status: (if $ready == "yes" then "True" else "False" end)}]}},
      {metadata: {name: "postgres-setup-x", labels: {}, ownerReferences: [{kind: "Job", name: "postgres-setup"}]}, status: {conditions: []}}]}' ;;
  "delete pod") echo "$3" >> "$FAKE/deleted" ;;
  *) echo "not expected: kubectl $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/kubectl"

# try <the Pods deleted> <what> <rounds>...
try() {
  local expected=$1 what=$2 got
  shift 2
  printf '%s\n' "$@" > "$work/rounds"
  rm -f "$work/deleted" "$work/looked"
  PATH="$work/bin:$PATH" FAKE=$work UNBLOCK_SECONDS=${SECONDS_LEFT:-20} UNBLOCK_PAUSE=0 bash "$root/scripts/unblock.sh" database prod > "$work/output" 2>&1 \
    || { echo "::error::$what: ended red: $(cat "$work/output")"; failed=1; }
  got=$({ cat "$work/deleted" 2> /dev/null || true; } | tr '\n' ' ')
  if [[ "${got% }" == "$expected" ]]; then
    echo "ok  $what"
  else
    echo "::error::$what: deleted ${got:-nothing}, expected ${expected:-nothing}: $(cat "$work/output")"
    failed=1
  fi
}
# The templates: "new" is the broken one, "older" the one that comes back.
try "" "a service without a StatefulSet" "none none none no"
try "" "the database runs, something else has failed" "new new new yes"
try "postgres-0" "the broken Pod goes once the old template is there" "new new new no" "older new new no" "older older new no" "older older older no" "older older older yes"
SECONDS_LEFT=0 try "" "the broken Pod stays while its own template is the newest" "new new new no"
SECONDS_LEFT=0 try "" "and while nobody has looked at the old one yet" "older new new no"

exit "$failed"
