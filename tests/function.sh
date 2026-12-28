#!/usr/bin/env bash
# Tries scripts/function-build.sh and scripts/function.sh with an Azure that is only a file: a good version stays, a broken
# one makes room for the one before.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# A repository whose package is a text: how that version behaves.
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
git init --quiet --initial-branch=main "$work/source"
mkdir "$work/source/scripts"
cat > "$work/source/scripts/package.sh" << 'EOF'
cp behaves "$1"
EOF
version() {
  echo "$1" > "$work/source/behaves"
  git -C "$work/source" add . && git -C "$work/source" commit --quiet --message "$1"
  git -C "$work/source" rev-parse HEAD
}
good=$(version good)
silent=$(version silent)     # starts, and does not refuse a caller without a token
stranger=$(version stranger) # the page may not call it
quiet=$(version quiet)       # the headers for the page are missing
unbuilt=$(version unbuilt)   # the build fails
refused=$(version refused)   # Azure does not take it

mkdir "$work/bin"
cat > "$work/bin/az" << 'EOF'
#!/usr/bin/env bash
[[ "$*" == "functionapp deployment source config-zip --resource-group rso-functions-rg --name chance-audit-export --src "*" --build-remote false --output none" ]] \
  || { echo "not expected: az $*" >&2; exit 1; }
if [[ "$(cat "${10}")" == refused ]]; then exit 1; fi
cp "${10}" "$FAKE/runs"
cat "$FAKE/runs" >> "$FAKE/deployed"
EOF
cat > "$work/bin/npm" << 'EOF'
#!/usr/bin/env bash
echo "npm $1" >> "$FAKE/npm"
[[ "$1" != run || "$(cat behaves)" != unbuilt ]]
EOF
cat > "$work/bin/curl" << 'EOF'
#!/usr/bin/env bash
runs=$(cat "$FAKE/runs")
[[ "${@: -1}" == https://chance-audit-export.azurewebsites.net/api/audit-export ]] || exit 6
if [[ " $* " == *" -X OPTIONS "* ]]; then
  if [[ "$runs" != stranger ]]; then printf 'HTTP/2 204\r\nAccess-Control-Allow-Origin: https://page.example\r\n\r\n'; fi
  exit 0
fi
while (($# > 0)); do
  case $1 in -o) body=$2 ;; -D) headers=$2 ;; esac
  shift
done
printf 'HTTP/2 401\r\n' > "$headers"
if [[ "$runs" != quiet ]]; then printf 'access-control-expose-headers: X-Export-Rows, X-Export-Truncated\r\n' >> "$headers"; fi
if [[ "$runs" == silent ]]; then echo '<html>Your app is running</html>' > "$body"; printf 200; exit 0; fi
echo '{"type":"urn:chance:problem:unauthorized","status":401}' > "$body"
printf 401
EOF
chmod +x "$work/bin/"*

# try <what> <exit code> <the versions deployed, in order> <words of the summary> <arguments>...
try() {
  local what=$1 code=$2 deployed=$3 words=$4 got=0 did
  shift 4
  rm -rf "$work/runs" "$work/deployed" "$work/summary" "$work/packages"
  # As in the workflow: what is deployed is only what the first script has packed.
  PATH="$work/bin:$PATH" FAKE=$work SOURCE=$work/source bash "$root/scripts/function-build.sh" "$work/packages" "$@" \
    > "$work/output" 2>&1 || got=$?
  if ((got == 0)); then
    rm -f "$work/npm"
    PATH="$work/bin:$PATH" FAKE=$work APPLICATION=https://page.example FUNCTION_PATIENCE=0 FUNCTION_PAUSE=0 \
      GITHUB_STEP_SUMMARY=$work/summary bash "$root/scripts/function.sh" "$work/packages" "$@" >> "$work/output" 2>&1 || got=$?
    if [[ -e "$work/npm" ]]; then echo "::error::npm ran beside the login"; failed=1; fi
  fi
  did=$({ cat "$work/deployed" 2> /dev/null || true; } | tr '\n' ' ')
  if [[ "$got" == "$code" && "${did% }" == "$deployed" ]] && grep -q "$words" "$work/output"; then
    echo "ok  $what"
  else
    echo "::error::$what: exit $got, deployed: ${did:-nothing}: $(tail -n 5 "$work/output")"
    failed=1
  fi
}
grep -qE '^revision: [0-9a-f]{40}$' "$root/functions/audit-export.yaml" \
  || { echo "::error::functions/audit-export.yaml names no full commit"; failed=1; }

try "a good version stays" 0 "good" "runs ${good:0:7}" "$good" "$silent"
try "the first version of all" 0 "good" "runs ${good:0:7}" "$good"
try "one that does not refuse makes room for the one before" 1 "silent good" "${good:0:7} runs again" "$silent" "$good"
try "one the page may not call too" 1 "stranger good" "may not call it" "$stranger" "$good"
try "a broken first version has nothing to go back to" 1 "silent" "no version before" "$silent"
try "the same version once more" 1 "silent" "no version before" "$silent" "$silent"
try "the one before does not work either" 1 "stranger silent" "does not either" "$stranger" "$silent"
try "missing headers are only a warning" 0 "quiet" "cannot read X-Export-Truncated" "$quiet" "$good"
try "nothing is deployed when the build fails" 1 "" "could not be built" "$unbuilt" "$good"
try "one that Azure does not take" 1 "good" "did not take the package" "$refused" "$good"
try "a version before that cannot be built any more is no way back" 1 "silent" "no package of ${unbuilt:0:7}" "$silent" "$unbuilt"
try "nor does it stop a good one" 0 "good" "runs ${good:0:7}" "$good" "$unbuilt"
try "a branch is no commit" 64 "" "not a full commit" main

# The packages of npm must never run in a job that can log in to Azure.
login=$(sed -n '/^  deploy:/,$p' "$root/.github/workflows/function.yml")
rest=$(sed '/^  deploy:/,$d' "$root/.github/workflows/function.yml")
if grep -qE '^ *(environment: |id-token: |uses: azure/|.*secrets\.)' <<< "$rest" || grep -qE 'npm|setup-node|function-build' <<< "$login"; then
  echo "::error::the workflow function builds where it is logged in"
  failed=1
else
  echo "ok  the build has no login, the login no build"
fi

exit "$failed"
