#!/usr/bin/env bash
# Makes the Secret <service>-env from the lines KEY=value in the variable APP_ENV, and restarts what reads it when a value
# has changed. Prints no value.
#   APP_ENV=... apply-secret.sh <service> <namespace>
set -euo pipefail

service=$1 namespace=$2
if [[ -z "${APP_ENV:-}" ]]; then
  echo "$service: no settings given, its Secret stays as it is"
  exit 0
fi

# GitHub masks an organization secret as a whole, not each value in it. The runner reads %25, %0D and %0A in a command as
# %, CR and LF, so those are escaped first.
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
  while IFS= read -r line; do
    if [[ "$line" != *=* || "$line" == '#'* ]]; then continue; fi
    value=${line#*=}
    if [[ -n "$value" ]]; then
      value=${value//%/%25}
      echo "::add-mask::${value//$'\r'/%0D}"
    fi
  done <<< "$APP_ENV"
fi

umask 077
file=$(mktemp)
trap 'rm -f "$file"' EXIT
printf '%s\n' "$APP_ENV" > "$file"

# In a new cluster the Secrets come first, before Argo CD makes the namespaces.
kubectl create namespace "$namespace" --dry-run=client --output json \
  | kubectl apply --server-side --field-manager=deployments -f - > /dev/null

# Only the values count, so a changed order or an empty line restarts nothing.
hash=$(grep -E '^[^#]+=' "$file" | sort | sha256sum | cut -d' ' -f1)
old=$(kubectl get secret "$service-env" --namespace "$namespace" --ignore-not-found --output json)
before=$(jq -r '.metadata.annotations["chance/values-sha256"] // empty' <<< "$old")
if [[ "$hash" == "$before" ]]; then
  echo "$service: unchanged"
  exit 0
fi

# Server-side: a client-side apply would keep a copy of the values in an annotation. The hash comes last, when everything
# that reads the Secret has been told; a run that stops before is repeated as a whole by the next one.
new=$(kubectl create secret generic "$service-env" --namespace "$namespace" --from-env-file="$file" --dry-run=client --output json \
  | jq '.metadata.annotations["chance/values-sha256"] = "unfinished"')
kubectl apply --server-side --field-manager=deployments --force-conflicts -f - <<< "$new" > /dev/null
echo "$service: Secret $service-env is set"

# Read only while a database is empty. Later the old value stays valid whatever stands here, a leaked one too.
case $service in
  identity) first='_CLIENT_SECRET$|^SMTP_|^GOOGLE_|^PLATFORM_ADMIN_|^KC_BOOTSTRAP_' where=Keycloak ;;
  database) first='^POSTGRES_PASSWORD$' where=PostgreSQL ;;
  *) first='^$' where= ;;
esac
unread=$(jq -rs --arg first "$first" 'if length < 2 then empty else
  .[0].data as $old | .[1].data | to_entries | map(select((.key | test($first)) and $old[.key] != null and $old[.key] != .value) | .key) | join(", ") end' <<< "$old$new")
if [[ -n "$unread" ]]; then
  echo "::warning::$service: $unread changed, but $where keeps the old value until it is changed there by hand (README, Secrets)"
fi

# A Pod reads its settings only when it starts. The first time there is nothing to restart: Pods that came before their
# Secret start again by themselves.
if [[ -n "$before" && "$service" != database ]]; then
  kubectl rollout restart deployment --namespace "$namespace" --selector "app.kubernetes.io/instance=$service"
  # kubectl cannot restart a Rollout, but its annotation can: it makes a new version of the service, so the new values are
  # tried as well before they get users.
  definition=$(kubectl get crd rollouts.argoproj.io --ignore-not-found --output name)
  if [[ -n "$definition" ]]; then
    now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    restart=$(jq -nc --arg now "$now" '{spec: {template: {metadata: {annotations: {"kubectl.kubernetes.io/restartedAt": $now}}}}}')
    rollouts=$(kubectl get rollouts.argoproj.io --namespace "$namespace" --selector "app.kubernetes.io/instance=$service" --output name)
    for rollout in $rollouts; do
      kubectl patch "$rollout" --namespace "$namespace" --type merge --patch "$restart"
    done
  fi
elif [[ -n "$before" ]]; then
  # The server keeps running; its setup job hands the new passwords to the roles, and it runs with every sync. Without
  # Argo CD, or without the application, there is no job yet. Asked one after the other, and not inside [[ ]], so that a
  # request that fails ends the script instead of looking like "not there".
  application=$(kubectl get crd applications.argoproj.io --ignore-not-found --output name)
  if [[ -n "$application" ]]; then
    application=$(kubectl get application database --namespace argocd --ignore-not-found --output name)
  fi
  if [[ -n "$application" ]]; then
    bash "$(dirname "$0")/sync.sh" database apply-secret
    echo "database: the setup job runs again"
  fi
fi
kubectl annotate secret "$service-env" --namespace "$namespace" "chance/values-sha256=$hash" --overwrite > /dev/null
