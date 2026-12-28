#!/usr/bin/env bash
# Tries scripts/take-back.sh against a GitHub that is only a file and does not always answer.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# The history of a service: one version that worked, and the one that has failed.
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
good=$(printf 'a%.0s' {1..40}) bad=$(printf 'b%.0s' {1..40}) newer=$(printf 'c%.0s' {1..40})
git init --quiet --initial-branch=main "$work/repository"
cd "$work/repository"
mkdir -p apps/versions
for revision in "$good" "$bad"; do
  printf 'revision: "%s"\nimage: %s\n' "$revision" "${revision:0:7}" > apps/versions/web.yaml
  git add . && git commit --quiet --message "Release web ${revision:0:7}"
done

# Each call takes the next word of "answers": ok, 502, 409 or lost (written, but the answer does not arrive).
mkdir "$work/bin"
cat > "$work/bin/gh" << 'EOF'
#!/usr/bin/env bash
answer=ok
if [[ -s "$FAKE/answers" ]]; then
  answer=$(head -n 1 "$FAKE/answers")
  sed -i 1d "$FAKE/answers"
fi
case $answer in 502 | 409) echo "gh: HTTP $answer" >&2; exit 1 ;; esac
if [[ "$*" == "api -X PUT "* ]]; then
  # Without the blob it replaces, a write would go over a newer release; GitHub refuses it.
  if [[ " $* " != *" sha=blob "* ]]; then echo "gh: HTTP 422" >&2; exit 1; fi
  for field in "$@"; do case $field in content=*) base64 -d <<< "${field#content=}" > "$FAKE/main.yaml" ;; esac; done
  if [[ $answer == lost ]]; then echo "error connecting to api.github.com" >&2; exit 1; fi
  echo https://github.com/org/deployments/commit/1
else
  jq -rn --arg content "$(base64 "$FAKE/main.yaml")" '{sha: "blob", content: $content}' | jq -r "${@: -1}"
fi
EOF
chmod +x "$work/bin/gh"

# try <exit code> <the version on main after it> <what> <the version on main before it> <answers of GitHub>...
try() {
  local code=$1 after=$2 what=$3 before=$4 got=0
  shift 4
  printf 'revision: "%s"\n' "$before" > "$work/main.yaml"
  : > "$work/answers"
  if (($# > 0)); then printf '%s\n' "$@" > "$work/answers"; fi
  PATH="$work/bin:$PATH" FAKE=$work GITHUB_REPOSITORY=org/deployments TAKE_BACK_PAUSE=0 \
    bash "$root/scripts/take-back.sh" web "$bad" "$good" > "$work/output" 2>&1 || got=$?
  if [[ "$got" == "$code" ]] && grep -q "$after" "$work/main.yaml"; then
    echo "ok  $what"
  else
    echo "::error::$what: exit $got, main is at $(head -n 1 "$work/main.yaml"): $(tail -n 3 "$work/output")"
    failed=1
  fi
}
try 0 "$good" "the version before comes back" "$bad"
try 0 "$good" "also when GitHub does not answer the read" "$bad" 502 502
try 0 "$good" "or the write" "$bad" ok 502 ok 502
try 0 "$good" "another commit at the same moment" "$bad" ok 409
try 0 "$good" "the write got through and only its answer was lost" "$bad" ok lost
try 0 "$newer" "a newer release stays" "$newer"
try 0 "$newer" "also when it shows only at the second look" "$newer" 502
try 1 "$bad" "a GitHub that stays away ends red" "$bad" 502 502 502 502 502 502

exit "$failed"
