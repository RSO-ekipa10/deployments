#!/usr/bin/env bash
# Brings the audit export to Azure Functions: builds and packs a commit of its repository, deploys it and asks it from
# outside. When it does not answer as it should, the commit before comes back, and this ends red.
#   function.sh <commit> [<the commit to go back to>]
# Needs an Azure login, git, node 24, npm, zip and curl. APPLICATION is the address of the page that calls the function.
set -euo pipefail

commit=${1:?function.sh <commit> [<the commit to go back to>]}
before=${2:-}
source=${SOURCE:-https://github.com/RSO-ekipa10/audit-export}
group=${FUNCTION_GROUP:-rso-functions-rg}
app=${FUNCTION_APP:-chance-audit-export}
address=https://$app.azurewebsites.net/api/audit-export
application=${APPLICATION:?APPLICATION is the address of the page, for example https://chance.example}
patience=${FUNCTION_PATIENCE:-180}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
say() { echo "$1" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"; }
[[ "$application" =~ ^https://[a-z0-9.-]+$ ]] || { echo "::error::APPLICATION is \"$application\"" >&2; exit 64; }
for one in "$commit" ${before:+"$before"}; do
  [[ "$one" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::\"$one\" is not a full commit" >&2; exit 64; }
done

build() { # commit
  local folder=$work/$1
  git init --quiet "$folder" && git -C "$folder" fetch --quiet --depth 1 "$source" "$1" && git -C "$folder" checkout --quiet FETCH_HEAD &&
    (cd "$folder" && npm ci --no-audit --no-fund --loglevel=error && npm run build && bash scripts/package.sh "$work/$1.zip")
}

deploy() { # commit
  problem="Azure did not take the package"
  # It has its dependencies, so nothing is built over there.
  az functionapp deployment source config-zip --resource-group "$group" --name "$app" --src "$work/$1.zip" \
    --build-remote false --output none
}

# Works while the cluster is off: a caller without a token is refused before the audit service is asked. An app without code
# answers 404, one with a wrong setting 500.
answers() {
  local body status allowed
  status=$(curl -s -m 30 -o "$work/body" -D "$work/headers" -w '%{http_code}' -H "Origin: $application" "$address") || status=000
  body=$(cat "$work/body" 2> /dev/null || true)
  if [[ "$status" != 401 || "$body" != *urn:chance:problem:unauthorized* ]]; then
    problem="without a token it answered $status: ${body:0:200}"
    return 1
  fi
  allowed=$(curl -s -m 30 -o /dev/null -D - -X OPTIONS -H "Origin: $application" -H "Access-Control-Request-Method: GET" \
    -H "Access-Control-Request-Headers: authorization,x-correlation-id" "$address" | tr -d '\r' |
    sed -n 's/^access-control-allow-origin: //Ip') || allowed=
  if [[ "$allowed" != "$application" ]]; then
    problem="the page $application may not call it (allowed: ${allowed:-nobody})"
    return 1
  fi
}

works() { # tries until patience runs out: the first request starts an instance
  local end=$((SECONDS + patience))
  until answers; do
    if ((SECONDS >= end)); then return 1; fi
    sleep "${FUNCTION_PAUSE:-5}"
  done
}

build "$commit" || { say "::error::${commit:0:7} could not be built. Nothing was deployed."; exit 1; }
if deploy "$commit" && works; then
  say "The function runs ${commit:0:7} and refuses a caller without a token: $address"
  # Without these the page cannot tell whether a file was cut.
  if ! grep -qi '^access-control-expose-headers:.*x-export-truncated' "$work/headers"; then
    say "::warning::The platform does not pass Access-Control-Expose-Headers on: a page cannot read X-Export-Truncated."
  fi
  exit 0
fi

say "::error::${commit:0:7} does not work: $problem"
if [[ -z "$before" || "$before" == "$commit" ]]; then
  say "There is no version before it to go back to."
  exit 1
fi
if build "$before" && deploy "$before" && works; then
  say "${before:0:7} runs again. Revert the commit here, or name a newer one."
else
  say "::error::${before:0:7}, which worked before, does not either: $problem"
fi
exit 1
