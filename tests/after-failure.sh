#!/usr/bin/env bash
# Tries scripts/after-failure.sh against a cluster and a GitHub that are only files: which version comes back, and when none may.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0
revision() { printf "$1%.0s" {1..40}; }

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
git init --quiet --initial-branch=main "$work/repository"
cd "$work/repository"
mkdir -p apps/versions
release() { # <service> <letter> <who wrote it>
  printf 'revision: "%s"\n' "$(revision "$2")" > "apps/versions/$1.yaml"
  git add . && git commit --quiet --message "${3:-Release $1 $(revision "$2" | cut -c1-7)}"
}
for letter in a b c d; do release web $letter; done
for letter in a d; do release gateway $letter; done
release tenants a && release tenants d "Try the new limits"

mkdir "$work/bin"
cat > "$work/bin/kubectl" << 'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "get application") if [[ -e "$FAKE/away" ]]; then exit 1; fi; cat "$FAKE/application.json" ;;
  "get deployment") exit 1 ;;
  "get statefulset" | "get pod") echo '{"items": []}'; echo "$2" >> "$FAKE/unblocked" ;;
  *) echo "not expected: kubectl $*" >&2; exit 1 ;;
esac
EOF
cat > "$work/bin/gh" << 'EOF'
#!/usr/bin/env bash
path=$(sed -n 's|.*/contents/\(apps/versions/[a-z-]*\.yaml\).*|\1|p' <<< "$*")
if [[ "$*" == "api -X PUT "* ]]; then
  for field in "$@"; do case $field in content=*) base64 -d <<< "${field#content=}" | cut -c12 > "$FAKE/back" ;; esac; done
else
  jq -rn --arg content "$(base64 "$path")" '{sha: "blob", content: $content}' | jq -r "${@: -1}"
fi
EOF
chmod +x "$work/bin/"*

# try <the letter that comes back, or none> <what> <application> <versions whose sync has passed, the newest last>
try() {
  local expected=$1 what=$2 name=$3 passed=$4 got code=0 letters=() letter
  rm -f "$work/back" "$work/unblocked"
  for letter in $passed; do letters+=("$(revision "$letter")"); done
  jq -n '{spec: {destination: {namespace: "prod"}}, status: {operationState: {message: "the smoke test has failed"},
    history: [$ARGS.positional[] | {source: {targetRevision: .}}]}}' --args "${letters[@]}" > "$work/application.json"
  PATH="$work/bin:$PATH" FAKE=$work GITHUB_REPOSITORY=org/deployments GITHUB_STEP_SUMMARY="$work/summary" TAKE_BACK_PAUSE=0 UNBLOCK_PAUSE=0 AFTER_FAILURE_PAUSE=0 \
    bash "$root/scripts/after-failure.sh" "$name:$(revision d)" > "$work/output" 2>&1 || code=$?
  got=$(cat "$work/back" 2> /dev/null || echo none)
  if [[ "$got" != "$expected" || "$code" != "$([[ $expected == none ]] && echo 1 || echo 0)" ]]; then
    echo "::error::$what: $got came back (exit $code), expected $expected: $(tail -n 5 "$work/output")"
    failed=1
  elif [[ "$expected" != none && ! -e "$work/unblocked" ]]; then
    echo "::error::$what: nobody looked for a Pod that holds up the version before"
    failed=1
  else
    echo "ok  $what"
  fi
}
try b "the newest version that has worked, not the one before in Git" web "a b"
try none "a version that has worked before stays: the cause is somewhere else" web "a b d"
OUTSIDE=yes try b "but not when nobody gets in from outside since it came" web "a b d"
try none "what a person has written is for a person" tenants "a"
OUTSIDE=yes try none "also from outside" tenants "a d"
try a "Traefik has its values from the gateway, so that one goes back" traefik "a"
try none "a service that has never worked" web ""
touch "$work/away"
try none "a cluster that does not answer" web "a b"

exit "$failed"
