#!/usr/bin/env bash
# Tries scripts/stop-later.sh against a GitHub that is only a function: when it stops the cluster, and when it must not.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# Answers from the two files, with the script's own jq filter, and writes down what would have been started. While "down" has
# lines, each question takes one and gets no answer.
mkdir "$work/bin"
cat > "$work/bin/gh" << 'EOF'
#!/usr/bin/env bash
if [[ -s "$FAKE/down" ]]; then
  sed -i 1d "$FAKE/down"
  echo "gh: HTTP 502" >&2
  exit 1
fi
case "$*" in
  "api "*/workflows/cluster.yml/runs*) jq -r "${@: -1}" "$FAKE/runs.json" ;;
  "api "*/runs/*) jq -r "${@: -1}" "$FAKE/run.json" ;;
  "workflow run cluster.yml "*"action=off") touch "$FAKE/stopped" ;;
  *) echo "not expected: gh $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/gh"

ago() { date -u -d "$1 minutes ago" +%FT%TZ; }
# try <stops, leaves or refuses> <what> <minutes since this start> <minutes since another start> [<KEEP_RUNNING_UNTIL> [<how that
# one ended>]]
try() {
  local result code=0
  rm -f "$work/stopped"
  : > "$work/down"
  if ((${DOWN:-0} > 0)); then seq "$DOWN" > "$work/down"; fi
  # A status and a stop are newer than the start, as they often are.
  jq -n --arg this "$(ago "$3")" --arg other "$(ago "$4")" --arg now "$(ago 0)" --arg end "${6:-}" '{workflow_runs: [
    {id: 902, display_title: "Cluster status", run_started_at: $now}, {id: 901, display_title: "Cluster off", run_started_at: $now},
    {id: 200, display_title: "Cluster on", run_started_at: $other, conclusion: (if $end == "" then null else $end end)},
    {id: 100, display_title: "Cluster on", run_started_at: $this, conclusion: null}]}' > "$work/runs.json"
  jq -n --arg at "$(ago "$3")" '{run_started_at: $at}' > "$work/run.json"
  PATH="$work/bin:$PATH" FAKE=$work GITHUB_REPOSITORY=org/deployments GITHUB_RUN_ID=100 KEEP_RUNNING_UNTIL=${5:-} \
    GITHUB_STEP_SUMMARY=/dev/null STOP_LATER_PAUSE=0 bash "$root/scripts/stop-later.sh" > "$work/output" 2>&1 || code=$?
  if ((code != 0)); then result=refuses; else result=leaves; fi
  if [[ -e "$work/stopped" ]]; then result=stops; fi
  if [[ "$result" == "$1" ]]; then
    echo "$result  $2"
  else
    echo "::error::$2: expected $1, got $result: $(cat "$work/output")"
    failed=1
  fi
}
try stops "four hours after the start" 246 3000
try leaves "a start that has a newer one after it" 246 90
try stops "an older run that was started again: the run with the higher number is from days ago" 246 3000
try stops "a newer start that somebody has cancelled, its stop as well" 246 90 "" cancelled
try leaves "a newer start that has failed, with its stop still to come" 246 90 "" failure
try refuses "right after the start, when the environment has no timer" 6 3000
try leaves "a day the cluster is to run through" 246 3000 "$(date +%F)"
try stops "the day after that" 246 3000 "$(date -d yesterday +%F)"
try stops "a date that is none" 246 3000 "tomorrow"
DOWN=3 try stops "a GitHub that answers only the fourth time" 246 3000

exit "$failed"
