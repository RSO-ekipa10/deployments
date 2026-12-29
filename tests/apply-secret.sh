#!/usr/bin/env bash
# Tries scripts/apply-secret.sh against a cluster that is only a file: who is restarted, and that no value gets into the log.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# "secret" is the Secret there, "calls" what was asked for, in order.
mkdir "$work/bin"
cat > "$work/bin/kubectl" << 'EOF'
#!/usr/bin/env bash
case "$*" in
  "create namespace "*) echo '{"kind": "Namespace"}' ;;
  "create secret "*)
    for argument in "$@"; do case $argument in --from-env-file=*) file=${argument#*=} ;; esac; done
    jq -R -n '{kind: "Secret", metadata: {}, data: ([inputs | select(test("^[^#]+=")) | capture("^(?<key>[^=]+)=(?<value>.*)$") | .value |= @base64] | from_entries)}' "$file" ;;
  "apply "*)
    object=$(cat)
    if [[ "$(jq -r .kind <<< "$object")" == Secret ]]; then echo "$object" > "$FAKE/secret"; echo apply >> "$FAKE/calls"; fi ;;
  "get secret "*) cat "$FAKE/secret" ;;
  "get crd "* | "get application database "*) echo there ;;
  "rollout restart "*) echo restart >> "$FAKE/calls"; [[ ! -e "$FAKE/broken" ]] ;;
  "annotate secret "*)
    echo hash >> "$FAKE/calls"
    for argument in "$@"; do case $argument in chance/*) value=${argument#*=} ;; esac; done
    changed=$(jq --arg value "$value" '.metadata.annotations["chance/values-sha256"] = $value' "$FAKE/secret")
    echo "$changed" > "$FAKE/secret" ;;
  *) echo "not expected: kubectl $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$work/bin/kubectl"

try() { # <what> <exit code> <calls> <values>
  local code=0 calls line value
  : > "$work/calls"
  PATH="$work/bin:$PATH" FAKE=$work GITHUB_ACTIONS=true APP_ENV=$4 bash "$root/scripts/apply-secret.sh" "${SERVICE:-tenants}" prod > "$work/output" 2>&1 || code=$?
  calls=$(paste -sd ' ' "$work/calls")
  if [[ "$code $calls" != "$2 $3" ]]; then
    echo "::error::$1: exit $code after \"$calls\", expected $2 after \"$3\": $(tail -n 3 "$work/output")"
    failed=1
    return
  fi
  while IFS= read -r line; do
    if [[ "$line" != [A-Z]*=?* ]]; then continue; fi
    value=${line#*=}
    if ! grep -qxF "::add-mask::${value//%/%25}" "$work/output" || grep -v '^::add-mask::' "$work/output" | grep -qF -- "$value"; then
      echo "::error::$1: a value is not masked, or stands in the log"
      failed=1
      return
    fi
  done <<< "$4"
  echo "ok  $1"
}
: > "$work/secret"
try "a new Secret restarts nothing" 0 "apply hash" $'# of tests\nONE_KEY=first-value\nTWO_KEY=100%25=sure'
try "the same values in another order change nothing" 0 "" $'TWO_KEY=100%25=sure\n\nONE_KEY=first-value'
try "another value restarts the service" 0 "apply restart hash" $'ONE_KEY=other-value\nTWO_KEY=100%25=sure'
touch "$work/broken"
try "a restart that fails leaves the work unfinished" 1 "apply restart" 'ONE_KEY=third-value'
rm "$work/broken"
try "so the next run does all of it again" 0 "apply restart hash" 'ONE_KEY=third-value'
try "no settings at all leave the Secret as it is" 0 "" ''

exit "$failed"
