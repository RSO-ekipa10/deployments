{{/*
How Argo CD treats an application. selfHeal undoes changes made by hand; it never tries a version again whose sync has
failed, so the retries have to last as long as one try may take (controller.sync.timeout.seconds). Takes "keep", true for
an application whose objects must survive a mistake in this repository, and "ignores", true when the application lists
fields that others change.
*/}}
{{- define "apps.syncPolicy" -}}
syncPolicy:
  automated:
    prune: true
    selfHeal: true
  syncOptions:
    - ServerSideApply=true
    {{- if .ignores }}
    - RespectIgnoreDifferences=true
    {{- end }}
    {{- if .keep }}
    - Prune=false
    - Delete=false
    {{- end }}
  retry:
    limit: 10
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
