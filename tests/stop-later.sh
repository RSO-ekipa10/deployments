#!/usr/bin/env bash
# Tries scripts/stop-later.sh against a GitHub that is only a function: when it stops the cluster, and when it must not.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# Answers from the two files, with the script's own jq filter, and writes down what would have been started.
mkdir "$work/bin"
cat > "$work/bin/gh" << 'EOF'
#!/usr/bin/env bash
case "$*" in
  "api "*/workflows/cluster.yml/runs*) jq -r "${@: -1}" "$FAKE/runs.json" ;;
  "api "*/runs/*) jq -r "${@: -1}" "$FAKE/run.json" ;;
  "workflow run cluster.yml "*"action=off") touch "$FAKE/stopped" ;;
  *) echo "not expected: gh $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/gh"

# try <stops, leaves or refuses> <what> <minutes since the start> <id of the newest start> [<KEEP_RUNNING_UNTIL> [<how it ended>]]
try() {
  local result code=0
  rm -f "$work/stopped"
  # A status and a stop are newer than the start, as they often are.
  jq -n --argjson newest "$4" --arg end "${6:-}" '{workflow_runs: [{id: 902, display_title: "Cluster status"},
    {id: 901, display_title: "Cluster off"}, {id: $newest, display_title: "Cluster on", conclusion: (if $end == "" then null else $end end)},
    {id: 100, display_title: "Cluster on", conclusion: null}, {id: 7, display_title: "Cluster on", conclusion: "success"}]}' > "$work/runs.json"
  jq -n --arg at "$(date -u -d "$3 minutes ago" +%FT%TZ)" '{run_started_at: $at}' > "$work/run.json"
  PATH="$work/bin:$PATH" FAKE=$work GITHUB_REPOSITORY=org/deployments GITHUB_RUN_ID=100 KEEP_RUNNING_UNTIL=${5:-} \
    GITHUB_STEP_SUMMARY=/dev/null bash "$root/scripts/stop-later.sh" > "$work/output" 2>&1 || code=$?
  if ((code != 0)); then result=refuses; else result=leaves; fi
  if [[ -e "$work/stopped" ]]; then result=stops; fi
  if [[ "$result" == "$1" ]]; then
    echo "$result  $2"
  else
    echo "::error::$2: expected $1, got $result: $(cat "$work/output")"
    failed=1
  fi
}
try stops "four hours after the start" 246 100
try leaves "a start that has a newer one after it" 246 200
try stops "a newer start that somebody has cancelled, its stop as well" 246 200 "" cancelled
try leaves "a newer start that has failed, with its stop still to come" 246 200 "" failure
try refuses "right after the start, when the environment has no timer" 6 100
try leaves "a day the cluster is to run through" 246 100 "$(date +%F)"
try stops "the day after that" 246 100 "$(date -d yesterday +%F)"
try stops "a date that is none" 246 100 "tomorrow"

exit "$failed"
