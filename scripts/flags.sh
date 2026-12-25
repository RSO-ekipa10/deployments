#!/usr/bin/env bash
# Lists the feature flags in what render.sh has rendered, as the services will read them, and refuses one without a kind
# or an owner, and a release or experiment flag without a date or past it (ADR-073).
#   flags.sh <folder of render.sh>
# TODAY=<yyyy-mm-dd> stands in for the date. Needs yq 4 and jq.
set -euo pipefail

today=${TODAY:-$(date -u +%F)}
# Two weeks to take a flag out of the code before its date blocks every pull request here.
soon=$(date -u -d "$today + 14 days" +%F)
failed=0

for file in "$1"/*.yaml; do
  grep -q 'flags\.json' "$file" || continue
  service=$(basename "$file" .yaml)
  # Not read straight from the pipe: a file that cannot be read would then look like one without flags.
  flags=$(yq ea -o json -I 0 'select(.kind == "ConfigMap" and .data["flags.json"] != null)' "$file" |
    jq -r --arg today "$today" --arg soon "$soon" '
      .data["flags.json"] | fromjson | .flags | to_entries[]
      | .value as $flag | ($flag.metadata // {}) as $about | ($about.expires // "") as $expires
      | ($about.kind | IN("release", "experiment")) as $leaves
      | [ .key,
          $flag.defaultVariant + (if $flag.targeting then ", with the rule \($flag.targeting | tojson)" else "" end),
          (if ($about.kind // "") == "" then "has no kind"
           elif ($about.owner // "") == "" then "has no owner"
           elif $leaves and ($expires | test("^\\d{4}-\\d{2}-\\d{2}$") | not) then "is a \($about.kind) flag without a date (expires)"
           elif $expires != "" and $expires < $today then "should be gone since \($expires); its owner is \($about.owner)"
           else "-" end),
          (if $expires != "" and $expires >= $today and $expires <= $soon then "has to be gone after \($expires)" else "-" end)
        ] | join("\t")')
  while IFS=$'\t' read -r flag state problem warning; do
    [[ -n "$flag" ]] || continue
    echo "$service: $flag is $state"
    if [[ "$problem" != - ]]; then
      echo "::error::$service: the flag $flag $problem"
      failed=1
    fi
    if [[ "$warning" != - ]]; then echo "::warning::$service: the flag $flag $warning"; fi
  done <<< "$flags"
done

exit "$failed"
