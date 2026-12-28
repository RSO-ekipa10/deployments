#!/usr/bin/env bash
# Tries scripts/public.sh against a public address that is only a function.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0

# The first line of "answers" holds what /, /v1/me and /v1/internal say now; "-" is no answer at all.
mkdir "$work/bin"
cat > "$work/bin/curl" << 'EOF'
#!/usr/bin/env bash
read -r page me internal < "$FAKE/answers"
case ${@: -1} in
  https://chance.example/) now=$page ;;
  https://chance.example/v1/me) now=$me ;;
  https://chance.example/v1/internal) now=$internal ;;
  *) echo "not expected: curl $*" >&2; exit 2 ;;
esac
if [[ "$now" != "${EXPECTED[0]}" ]] && (($(wc -l < "$FAKE/answers") > 1)); then sed -i 1d "$FAKE/answers"; fi
if [[ "$now" == - ]]; then printf 000; exit 7; fi
printf '%s' "$now"
EOF
chmod +x "$work/bin/curl"

mkdir "$work/versions"
touch "$work/versions/"{gateway,identity,web}.yaml

# try <exit code> <words of the output> <what> <the seconds it may take> <answers, one line for each round>...
try() {
  local code=$1 words=$2 what=$3 patience=$4 got=0
  shift 4
  printf '%s\n' "$@" > "$work/answers"
  PATH="$work/bin:$PATH" FAKE=$work VERSIONS=$work/versions PUBLIC_PATIENCE=$patience PUBLIC_PAUSE=0.05 \
    bash "$root/scripts/public.sh" chance.example > "$work/output" 2>&1 || got=$?
  if [[ "$got" == "$code" ]] && grep -qF -- "$words" "$work/output"; then
    echo "ok  $what"
  else
    echo "::error::$what: exit $got: $(tail -n 3 "$work/output")"
    failed=1
  fi
}
try 0 "answers from outside" "everything as it should be" 0 "200 401 403"
try 1 "no answer (curl 7)" "nobody at that address" 0 "- - -"
try 1 "/ answers 404 and not 200" "a gateway without its routes" 0 "404 404 404"
try 1 "/v1/me answers 200 and not 401" "a gateway that lets everybody in" 0 "200 200 403"
try 1 "/v1/internal answers 200 and not 403" "internal routes that are open" 0 "200 401 200"
try 0 "answers from outside" "one that needs a moment" 5 "- - -" "404 404 404" "200 401 403"
rm "$work/versions/identity.yaml"
try 0 "identity has no version yet" "a cluster that is still being built" 0 "- - -"

exit "$failed"
