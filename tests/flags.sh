#!/usr/bin/env bash
# Tries the feature flags as they would be used on a bad day: a line in apps/values.yaml has to reach the file the service
# reads. Nothing else would notice that it does not, since most of the time there is no such line.
#   flags.sh [<folder of a chart with the flags deposits and withdrawals>]     default: payments at its pinned commit
# Needs git, helm 4, yq 4 and jq.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
one=0193f1c2-7a4e-7c3b-9d51-2f6a8b0c4e11
two=0193f1c2-7a4e-7c3b-9d51-2f6a8b0c4e12
failed=0

chart=${1:-}
if [[ -z "$chart" ]]; then
  revision=$(yq .revision "$root/apps/versions/payments.yaml")
  git init --quiet "$work/payments"
  git -C "$work/payments" fetch --quiet --depth 1 "$(yq .repositories "$root/apps/values.yaml")/payments" "$revision"
  git -C "$work/payments" checkout --quiet FETCH_HEAD
  chart=$work/payments/helm
fi

# Without what is switched right now: the pull request that pauses deposits has to pass this too.
cp -r "$root/apps" "$work/apps"
yq -i 'del(.services[].flags)' "$work/apps/values.yaml"

# The flags of payments in apps/values.yaml, as YAML.
apps() {
  echo "{ services: { payments: { flags: $1 } } }" > "$work/values.yaml"
  helm template apps "$work/apps" --namespace argocd --values "$work/values.yaml" 2> "$work/error"
}

# The file flags.json that payments then reads. The canary has a copy of its own: should the two differ, both come out here
# and no expectation fits.
flags() {
  local arguments=()
  while IFS= read -r how && IFS= read -r parameter; do arguments+=("$how" "$parameter"); done < <(apps "$1" |
    yq ea -o json -I 0 'select(.kind == "Application" and .metadata.name == "payments")' |
    jq -r '.spec.source.helm.parameters[] | (if .forceString then "--set-string" else "--set" end), .name + "=" + .value')
  helm template payments "$chart" --values "$chart/values-prod.yaml" "${arguments[@]}" |
    yq ea -o json -I 0 'select(.kind == "ConfigMap" and .data["flags.json"] != null)' |
    jq -s 'map(.data["flags.json"] | fromjson | .flags) | unique[]'
}

expect() {
  if [[ "$2" == "$3" ]]; then
    echo "ok       $1"
  else
    echo "::error::$1: $2 and not $3"
    failed=1
  fi
}

rule() { echo "{\"if\":[{\"in\":[{\"var\":\"tenant\"},[$1]]},\"$2\"]}"; }

is() { expect "$1: $2" "$(flags "$1" | jq -c ".$2 | [.defaultVariant, .targeting]")" "$3"; }
is '{}' deposits '["on",null]'
is '{ deposits: off }' deposits '["off",null]'
is '{ deposits: off }' withdrawals '["on",null]'
is '{ deposits: "off", withdrawals: on }' deposits '["off",null]'
is "{ deposits: { offFor: [$one, $two] } }" deposits "[\"on\",$(rule "\"$one\",\"$two\"" off)]"
is "{ withdrawals: { onFor: [$one] } }" withdrawals "[\"off\",$(rule "\"$one\"" on)]"

# What would do nothing, or something else than it seems to say.
refused() {
  if apps "$1" > /dev/null; then
    echo "::error::$1 was accepted"
    failed=1
  elif ! grep -q "payments: flag" "$work/error"; then
    echo "::error::$1 was refused for another reason: $(cat "$work/error")"
    failed=1
  else
    echo "refused  $1"
  fi
}
refused '{ deposits: paused }'
refused '{ deposits: }'
refused '{ deposits: {} }'
refused '{ deposits: { offFor: [] } }'
refused "{ deposits: { offFor: $one } }"
refused '{ deposits: { offFor: [acme] } }'
refused "{ deposits: { offfor: [$one] } }"
refused "{ deposits: { offFor: [$one], onFor: [$two] } }"
refused '{ Deposits: off }'

# scripts/flags.sh on a single flag with this metadata, on 15 March 2027.
listed() {
  local result
  rm -rf "$work/rendered" && mkdir "$work/rendered"
  jq -n --argjson about "$2" '{ kind: "ConfigMap", data: { "flags.json": ({ flags: { tips: { defaultVariant: "on", metadata: $about } } } | tojson) } }' > "$work/rendered/web.yaml"
  if TODAY=2027-03-15 bash "$root/scripts/flags.sh" "$work/rendered" > "$work/output"; then result=accepted; else result=refused; fi
  if grep -q '^::warning' "$work/output"; then result="$result with a warning"; fi
  expect "$2" "$result" "$1"
}
listed accepted '{ "kind": "ops", "owner": "radov02" }'
listed accepted '{ "kind": "release", "owner": "radov02", "expires": "2027-04-30" }'
listed 'accepted with a warning' '{ "kind": "release", "owner": "radov02", "expires": "2027-03-15" }'
listed refused '{ "kind": "release", "owner": "radov02", "expires": "2027-03-14" }'
listed refused '{ "kind": "release", "owner": "radov02" }'
listed refused '{ "kind": "experiment", "owner": "radov02", "expires": "spring" }'
listed refused '{ "kind": "ops" }'
listed refused '{ "owner": "radov02" }'
listed refused 'null'

echo '{ "kind": "ConfigMap", "data": { "flags.json": "{ broken" } }' > "$work/rendered/web.yaml"
if bash "$root/scripts/flags.sh" "$work/rendered" > "$work/output" 2>&1; then
  echo "::error::a file that cannot be read was accepted"
  failed=1
else
  echo "refused  a file that cannot be read"
fi

exit "$failed"
