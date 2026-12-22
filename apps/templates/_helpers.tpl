{{/*
How Argo CD treats an application. selfHeal undoes changes made by hand, and it is also what makes Argo CD try a version
again whose sync has failed, for example because the database was still starting.
*/}}
{{- define "apps.syncPolicy" -}}
syncPolicy:
  automated:
    prune: true
    selfHeal: true
  syncOptions:
    - ServerSideApply=true
  retry:
    limit: 4
    # A repaired version takes over at the next try instead of waiting for the last one.
    refresh: true
    backoff:
      duration: 10s
      factor: 2
      maxDuration: 1m
{{- end }}

{{/*
The file versions/<service>.yaml as a map, empty when there is none. A file that cannot be read must stop everything:
taken as "no version", it would remove the service. Takes "root" and "name".
*/}}
{{- define "apps.version" -}}
{{- $text := .root.Files.Get (printf "versions/%s.yaml" .name) }}
{{- if $text }}
{{- $version := fromYaml $text }}
{{- if not (regexMatch "^[0-9a-f]{40}$" (toString $version.revision)) }}
{{- fail (printf "versions/%s.yaml: revision must be a full commit SHA" .name) }}
{{- end }}
{{- toYaml $version }}
{{- end }}
{{- end }}
