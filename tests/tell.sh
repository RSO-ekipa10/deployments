#!/usr/bin/env bash
# Tries scripts/tell.sh against a GitHub that is only a function: one issue for each kind of failure, and comments on it.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

mkdir "$work/bin"
cat > "$work/bin/gh" << 'EOF'
#!/usr/bin/env bash
if [[ -s "$FAKE/down" ]]; then
  sed -i 1d "$FAKE/down"
  echo "gh: HTTP 502" >&2
  exit 1
fi
case "$1 $2" in
  "api --method")
    [[ "$*" == *" GET repos/org/deployments/issues "*"state=open"*"creator=github-actions[bot]"* ]] || { echo "not expected: gh $*" >&2; exit 1; }
    jq -r "${@: -1}" "$FAKE/issues.json"
    ;;
  "issue create")
    if [[ -e "$FAKE/nobody" && "$*" == *--assignee* ]]; then echo "could not assign user" >&2; exit 1; fi
    [[ "$*" == *--assignee* ]] && echo "assigned" >> "$FAKE/done"
    echo "created $6" >> "$FAKE/done"
    printf '%s\n' "$8" > "$FAKE/text"
    ;;
  "issue comment") echo "comment on $3" >> "$FAKE/done" ;;
  *) echo "not expected: gh $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/gh"

# try <what is done, in order> <what is tried> <open issues as JSON>
try() {
  local result code=0
  : > "$work/done"
  : > "$work/down"
  if ((${DOWN:-0} > 0)); then seq "$DOWN" > "$work/down"; fi
  echo "$3" > "$work/issues.json"
  PATH="$work/bin:$PATH" FAKE=$work GITHUB_REPOSITORY=org/deployments GITHUB_RUN_ID=100 GITHUB_SERVER_URL=https://github.com \
    TELL_PAUSE=0 bash "$root/scripts/tell.sh" "A release has failed" "Look at the summary" > "$work/output" 2>&1 || code=$?
  result=$(paste -sd, "$work/done")
  if [[ "$result" == "$1" && $code == 0 ]]; then
    echo "ok  $2"
  else
    echo "::error::$2: expected '$1', got '$result', exit $code: $(cat "$work/output")"
    failed=1
  fi
}
try "assigned,created A release has failed" "the first failure" '[]'
grep -qx "https://github.com/org/deployments/actions/runs/100" "$work/text" || { echo "::error::the issue does not lead to the run"; failed=1; }
grep -qx "Look at the summary" "$work/text" || { echo "::error::the issue does not say what to look at"; failed=1; }
try "comment on 7" "a second one while the issue is open" '[{"number": 7, "title": "A release has failed"}]'
try "assigned,created A release has failed" "a failure of another kind" '[{"number": 7, "title": "The cluster has not been stopped"}]'
try "assigned,created A release has failed" "a pull request with the same title" \
  '[{"number": 7, "title": "A release has failed", "pull_request": {}}]'
DOWN=3 try "comment on 7" "a GitHub that answers only the fourth time" '[{"number": 7, "title": "A release has failed"}]'
touch "$work/nobody"
try "created A release has failed" "a person who cannot be assigned" '[]'

exit "$failed"
