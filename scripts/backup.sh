#!/usr/bin/env bash
# One backup of the databases now, by the CronJob that otherwise makes it at night. A cluster that is off at night would
# never have one.
#   backup.sh <name of the run>
set -euo pipefail

job=postgres-backup-$1
prod() { kubectl --namespace prod "$@"; }

# On a line of its own: inside [[ ]] a request that fails would look like "no database".
cronjob=$(prod get cronjob postgres-backup --ignore-not-found --output name)
if [[ -z "$cronjob" ]]; then
  echo "no database yet, nothing to back up"
  exit 0
fi
prod create job "$job" --from=cronjob/postgres-backup
# "wait" knows one condition at a time, and a job that has failed never completes.
for _ in $(seq 60); do
  state=$(prod get job "$job" --output jsonpath='{range .status.conditions[?(@.status=="True")]}{.type} {end}') || state=
  case $state in
    *Complete*)
      prod logs "job/$job" --tail 5 || true
      exit 0
      ;;
    *Failed*) break ;;
  esac
  sleep "${BACKUP_PAUSE:-5}"
done
prod logs "job/$job" --tail 20 || true
echo "::error::the backup has not finished" >&2
exit 1
