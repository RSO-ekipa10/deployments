#!/usr/bin/env bash
# Tries scripts/not-tonight.sh against a GitHub that is only a function: which nights the cluster keeps running.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# Answers from the file, with the script's own jq filter; without the file GitHub is down.
mkdir "$work/bin"
cat > "$work/bin/gh" << 'EOF'
#!/usr/bin/env bash
case "$*" in
  "api "*/workflows/cluster.yml/runs*) jq -r "${@: -1}" "$FAKE/runs.json" ;;
  *) echo "not expected: gh $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/gh"

# try <stops or leaves> <what> <minutes since the newest start, "never" or "down"> [<KEEP_RUNNING_UNTIL> [<how that start ended>]]
try() {
  local result=stops code=0
  rm -f "$work/runs.json"
  : > "$work/github-output"
  case "$3" in
    down) ;;
    never) echo '{"workflow_runs": []}' > "$work/runs.json" ;;
    # A stop and a status are newer than the start, and an older start is there too.
    *) jq -n --arg at "$(date -u -d "$3 minutes ago" +%FT%TZ)" --arg now "$(date -u +%FT%TZ)" --arg end "${5:-success}" '{workflow_runs: [
        {display_title: "Cluster status", run_started_at: $now}, {display_title: "Cluster off", run_started_at: $now},
        {display_title: "Cluster on", run_started_at: $at, conclusion: $end}, {display_title: "Cluster on", run_started_at: "2026-12-25T08:00:00Z"}]}' \
        > "$work/runs.json" ;;
  esac
  PATH="$work/bin:$PATH" FAKE=$work GITHUB_REPOSITORY=org/deployments GITHUB_OUTPUT=$work/github-output KEEP_RUNNING_UNTIL=${4:-} \
    bash "$root/scripts/not-tonight.sh" > "$work/output" 2>&1 || code=$?
  if grep -qx "skip=true" "$work/github-output"; then result=leaves; fi
  if ((code != 0)); then result="ends with $code"; fi
  if [[ "$result" == "$1" ]]; then
    echo "$result  $2"
  else
    echo "::error::$2: expected $1, got $result: $(cat "$work/output")"
    failed=1
  fi
}
evening=$(date -d "12 hours ago" +%F)
try stops "a cluster started yesterday, whose own stop did not come" 1500
try leaves "a cluster started this morning, when the run comes late" 9
try leaves "one just before its own stop" 235
try stops "a start that somebody cancelled halfway, which left no stop behind" 40 "" cancelled
try stops "one just after it" 245
try stops "a cluster nobody ever started" never
try stops "while GitHub does not answer" down
try leaves "a day the cluster is to run through" 1500 "$(date -d "$evening + 1 day" +%F)"
try stops "the evening of the last such day" 1500 "$evening"
try stops "a date that is none" 1500 "tomorrow"
try leaves "a date that is none, but started this morning" 9 "tomorrow"

exit "$failed"
