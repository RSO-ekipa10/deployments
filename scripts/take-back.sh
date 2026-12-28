#!/usr/bin/env bash
# Writes the last version of a service that worked back to main, unless somebody has released a newer one meanwhile.
#   GH_TOKEN=... take-back.sh <service> <the failed revision> <the last revision that worked, or nothing>
# Needs a checkout with its history, and GITHUB_REPOSITORY.
set -euo pipefail

service=$1 failed=$2 good=${3:-}
path=apps/versions/$service.yaml
file=$(mktemp)
trap 'rm -f "$file" "$file.err"' EXIT

revision_in() { sed -n 's/^revision: *"\{0,1\}\([0-9a-f]*\).*/\1/p' "$1"; }

if [[ -z "$good" ]]; then
  echo "::error::no version of $service has worked yet: there is none to go back to, fix it forward" >&2
  exit 1
fi
# The version file as it was then: it also holds the image and the values of that release.
found=no
while read -r commit; do
  git show "$commit:$path" > "$file" 2> /dev/null || continue
  if [[ "$(revision_in "$file")" == "$good" ]]; then
    found=yes
    break
  fi
done < <(git log --format=%H -- "$path")
if [[ $found == no ]]; then
  echo "::error::$service worked at ${good:0:7}, but no version file here names that commit" >&2
  exit 1
fi

# Every failure is tried again, not only a conflict: a service that is updated with "Recreate" has no Pod left meanwhile. A
# repeat can do no harm, since the write names the blob it replaces: when the first one got through and only its answer was
# lost, the next look finds the version back already.
for attempt in 1 2 3 4 5 6; do
  if ((attempt > 1)); then sleep $(((attempt - 1) * ${TAKE_BACK_PAUSE:-5})); fi
  current=$(gh api "repos/$GITHUB_REPOSITORY/contents/$path?ref=main" --jq '.sha + " " + (.content | gsub("\n"; ""))' 2> "$file.err") || continue
  now=$(base64 -d <<< "${current#* }" | revision_in /dev/stdin)
  if [[ "$now" != "$failed" ]]; then
    echo "$service: main is at ${now:0:7} already, nothing to take back"
    exit 0
  fi
  # With the blob it replaces, so a release of the same service in between makes GitHub refuse this write.
  if gh api -X PUT "repos/$GITHUB_REPOSITORY/contents/$path" -f branch=main -f "sha=${current%% *}" \
    -f "message=Take back $service ${failed:0:7}, ${good:0:7} runs again" -f "content=$(base64 -w 0 "$file")" --jq .commit.html_url 2> "$file.err"; then
    exit 0
  fi
done
cat "$file.err" >&2
echo "::error::could not take $service back: write ${good:0:7} into $path by hand" >&2
exit 1
