#!/usr/bin/env bash
# Asks the public address what a browser would, through DNS, the load balancer, HTTPS and the gateway. The smoke tests run
# inside the cluster, so they would not see a wrong name or a certificate that has expired.
#   public.sh <host>
# Exit code: 0 the page opens, a call without a token is refused and the internal routes are closed; 1 it does not. Also 0
# while a cluster is being built and what answers there has no version yet.
set -euo pipefail

host=${1:?public.sh <host>}
versions=${VERSIONS:-$(cd "$(dirname "$0")/.." && pwd)/apps/versions}
patience=${PUBLIC_PATIENCE:-180} # after a start the load balancer takes a moment, and so does a new certificate
[[ "$host" =~ ^[a-z0-9.-]+$ ]] || { echo "::error::\"$host\" is no host name" >&2; exit 64; }
for name in gateway identity web; do
  if [[ ! -e "$versions/$name.yaml" ]]; then
    echo "https://$host is not asked: $name has no version yet."
    exit 0
  fi
done

wrong=
asked() { # <path> <the status it has to have>
  local got
  got=$(curl -s -m 10 -o /dev/null -w '%{http_code}' "https://$host$1") || got="no answer (curl $?)"
  if [[ "$got" != "$2" ]]; then
    wrong="$1 answers $got and not $2"
    return 1
  fi
}

end=$((SECONDS + patience))
until asked / 200 && asked /v1/me 401 && asked /v1/internal 403; do
  if ((SECONDS >= end)); then
    echo "::error::the services run, but not for the outside: https://$host$wrong" >&2
    exit 1
  fi
  sleep "${PUBLIC_PAUSE:-5}"
done
echo "https://$host answers from outside: the page, a call without a token, the closed routes."
