#!/usr/bin/env bash
# Tries scripts/backup.sh against a cluster that is only a word: "off" says that there is a backup only when there is one.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

mkdir "$work/bin"
cat > "$work/bin/kubectl" << 'EOF'
#!/usr/bin/env bash
case "$3 $4" in
  "get cronjob")
    case $STATE in
      unknown) exit 1 ;;
      none) ;;
      *) echo cronjob.batch/postgres-backup ;;
    esac ;;
  "create job") echo "$5" >> "$MADE" ;;
  "get job") if [[ "$STATE" == *" "* ]]; then echo "$STATE"; fi ;; # its conditions
  "logs "*) ;;
  *) echo "not expected: kubectl $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/kubectl"

try() { # <exit code> <jobs made> <what> <state of the database>
  local code=0 made
  : > "$work/made"
  PATH="$work/bin:$PATH" MADE=$work/made STATE=$4 BACKUP_PAUSE=0 bash "$root/scripts/backup.sh" 7-1 > "$work/output" 2>&1 || code=$?
  made=$(paste -sd ' ' "$work/made")
  if [[ "$code $made" == "$1 $2" ]]; then
    echo "ok  $3"
  else
    echo "::error::$3: exit $code after \"$made\", expected $1 after \"$2\": $(tail -n 3 "$work/output")"
    failed=1
  fi
}
try 0 postgres-backup-7-1 "a backup that is done" "SuccessCriteriaMet Complete "
try 1 postgres-backup-7-1 "one that has failed" "FailureTarget Failed "
try 1 postgres-backup-7-1 "one that never ends" running
try 0 "" "no database yet" none
try 1 "" "a cluster that does not say whether there is a database" unknown

exit "$failed"
