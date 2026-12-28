#!/usr/bin/env bash
# Tries scripts/power.sh against an Azure that is only a function: when the cluster counts as off, and how often it is asked.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# Each look at the cluster takes the next line of "states": <power> <provisioning>, or "down". Each request to start or stop
# takes the next word of "requests": ok or refused.
mkdir "$work/bin"
cat > "$work/bin/az" << 'EOF'
#!/usr/bin/env bash
next() {
  head -n 1 "$FAKE/$1"
  if (($(wc -l < "$FAKE/$1") > 1)); then sed -i 1d "$FAKE/$1"; fi
}
case "$1 $2" in
  "aks show")
    read -r power provisioning <<< "$(next states)"
    if [[ "$power" == down ]]; then exit 1; fi
    printf '%s\n%s\n' "$power" "$provisioning" ;;
  "aks start" | "aks stop")
    echo "$2" >> "$FAKE/asked"
    [[ "$(next requests)" == ok ]] || { echo "OperationNotAllowed" >&2; exit 1; } ;;
  *) echo "not expected: az $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/az"

# try <exit code> <requests sent> <what> <command> <the answers to the requests> <states>...
try() {
  local code=$1 asked=$2 what=$3 command=$4 requests=$5 got=0 sent
  shift 5
  printf '%s\n' "$@" > "$work/states"
  tr ' ' '\n' <<< "$requests" > "$work/requests"
  : > "$work/asked"
  PATH="$work/bin:$PATH" FAKE=$work RESOURCE_GROUP=group CLUSTER=cluster POWER_POLL_SECONDS=0.01 POWER_MINUTES=${MINUTES:-1} \
    timeout 20 bash "$root/scripts/power.sh" "$command" > "$work/output" 2>&1 || got=$?
  sent=$(wc -l < "$work/asked")
  if [[ "$got $sent" == "$code $asked" ]]; then
    echo "ok  $what"
  else
    echo "::error::$what: exit $got after $sent requests, expected $code after $asked: $(tail -n 3 "$work/output")"
    failed=1
  fi
}
try 0 1 "a stop that goes through" off ok "Running Succeeded" "Stopped Stopping" "Stopped Succeeded"
try 0 0 "a cluster that is off already" off ok "Stopped Succeeded"
try 0 2 "a stop that Azure refuses once" off "refused ok" "Running Succeeded" "Running Succeeded" "Stopped Stopping" "Stopped Succeeded"
try 1 3 "a stop that Azure refuses every time ends red" off refused "Running Succeeded"
try 0 2 "a stop that Azure takes and then fails is asked for again" off ok "Running Succeeded" "Stopped Stopping" "Running Failed" "Stopped Stopping" "Stopped Succeeded"
MINUTES=0 try 1 1 "power that says Stopped proves nothing while the operation goes on" off ok "Running Succeeded" "Stopped Stopping"
MINUTES=0 try 1 1 "nor after it has failed" off ok "Running Succeeded" "Stopped Failed"
try 0 1 "a start that goes through" on ok "Stopped Succeeded" "Running Starting" "Running Succeeded"
try 0 0 "a cluster that Azure is updating is waited for" settled ok "Running Upgrading" down "Running Succeeded"

exit "$failed"
