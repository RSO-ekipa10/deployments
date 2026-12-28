#!/usr/bin/env bash
# Tries scripts/steady.sh against a GitHub and an Azure that are only functions: when a version is followed in the cluster.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# Each question to GitHub takes the next word: the title of the run that is at work, "none", or "down".
mkdir "$work/bin"
cat > "$work/bin/gh" << 'EOF'
#!/usr/bin/env bash
[[ "$*" == "api "*"/workflows/cluster.yml/runs?status=in_progress "* ]] || { echo "not expected: gh $*" >&2; exit 1; }
read -r now < "$FAKE/github" || exit 1
if (($(wc -l < "$FAKE/github") > 1)); then sed -i 1d "$FAKE/github"; fi
case $now in
  down) echo "HTTP 502" >&2; exit 1 ;;
  none) echo '{"workflow_runs": []}' ;;
  *) jq -n --arg title "Cluster $now" '{workflow_runs: [{display_title: $title}]}' ;;
esac | jq -r "${@: -1}"
EOF
cat > "$work/bin/az" << 'EOF'
#!/usr/bin/env bash
[[ "$*" == "aks show "* ]] || { echo "not expected: az $*" >&2; exit 1; }
echo asked >> "$FAKE/azure"
if [[ "$POWER" == down ]]; then exit 1; fi
# Somebody may press the button in between: the second answer of Azure is another one.
printf '%s\tSucceeded\n' "$(cut -d/ -f"$(($(wc -l < "$FAKE/azure") > 1 ? 2 : 1))" <<< "$POWER/$POWER")"
EOF
chmod +x "$work/bin/"*

# try <what it prints> <what> <the cluster's power> <what GitHub says, one word for each question>...
try() {
  local expected=$1 what=$2 power=$3 got code=0
  shift 3
  printf '%s\n' "$@" > "$work/github"
  rm -f "$work/azure"
  got=$(PATH="$work/bin:$PATH" FAKE=$work POWER=$power GITHUB_REPOSITORY=org/deployments RESOURCE_GROUP=group CLUSTER=cluster \
    STEADY_PAUSE=0 STEADY_MINUTES=${MINUTES:-1} POWER_POLL_SECONDS=0 bash "$root/scripts/steady.sh" 2> "$work/output") || code=$?
  if [[ "$got" == "$expected" && "$code" == 0 ]]; then
    echo "$got  $what"
  else
    echo "::error::$what: expected $expected, got ${got:-nothing} ($code): $(tail -n 3 "$work/output")"
    failed=1
  fi
}
try Running "nobody touches the cluster" Running none none
try Stopped "a cluster that is off" Stopped none none
try Running "a start in progress, followed after its end" Running on on none none
try Stopped "somebody presses the button while Azure is asked: what counts is the state after it" Running/Stopped none off none none
try Running "new Secrets restart services, a version is followed after that" Running secrets none none
try Running "a question about the state is no switch" Running status status
try Running "GitHub does not answer at first" Running down none down none none
MINUTES=0 try Changing "a start that does not end in time" Running on
MINUTES=0 try Changing "a GitHub that never answers" Running down
POWER_MINUTES=0 try Changing "an Azure that never answers" down none none

exit "$failed"
