#!/usr/bin/env bash
# Builds and packs commits of the audit export, each as <folder>/<commit>.zip, for scripts/function.sh.
#   function-build.sh <folder> <commit> [<the commit to go back to>]
# Needs git, node 24, npm and zip, and must have no login at all: the packages of npm run here, with all their tools.
set -euo pipefail

folder=${1:?function-build.sh <folder> <commit> [<the commit to go back to>]}
commit=${2:?function-build.sh <folder> <commit> [<the commit to go back to>]}
before=${3:-}
source=${SOURCE:-https://github.com/RSO-ekipa10/audit-export}

for one in "$commit" ${before:+"$before"}; do
  [[ "$one" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::\"$one\" is not a full commit" >&2; exit 64; }
done
mkdir -p "$folder"
folder=$(cd "$folder" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

build() { # commit
  local copy=$work/$1
  git init --quiet "$copy" && git -C "$copy" fetch --quiet --depth 1 "$source" "$1" && git -C "$copy" checkout --quiet FETCH_HEAD &&
    (cd "$copy" && npm ci --no-audit --no-fund --loglevel=error && npm run build && bash scripts/package.sh "$folder/$1.zip")
}

build "$commit" || { echo "::error::${commit:0:7} could not be built. Nothing was deployed." >&2; exit 1; }
if [[ -n "$before" && "$before" != "$commit" ]]; then
  build "$before" || { rm -f "$folder/$before.zip"; echo "::warning::${before:0:7}, the version before, could not be built: there is no way back"; }
fi
