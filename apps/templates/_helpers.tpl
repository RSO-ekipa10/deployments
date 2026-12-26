{{/*
How Argo CD treats an application. selfHeal undoes changes made by hand; it never tries a version again whose sync has
failed, so the retries have to last as long as one try may take (controller.sync.timeout.seconds). A newer version waits
for the end of that try. Takes "keep", true for an application whose objects must survive a mistake in this repository,
"ignores", true when the application lists fields that others change, and "canary".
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
    {{- /* A canary that fails takes over two minutes. Two of them fit into one try; cut off by its end, the last one would be
    removed, and with it the reason. Not only one, because in a new cluster the database may come later. */}}
    limit: {{ ternary 1 10 (.canary | default false) }}
    backoff:
      duration: 10s
      factor: 2
      maxDuration: 1m
{{- end }}

{{/*
The file versions/<service>.yaml as a map, empty when there is none. A file that cannot be read, or an empty one, must
stop everything: taken as "no version", it would remove the service. Takes "root" and "name".
*/}}
{{- define "apps.version" -}}
{{- $path := printf "versions/%s.yaml" .name }}
{{- if .root.Files.Glob $path }}
{{- $version := fromYaml (.root.Files.Get $path) }}
{{- if not (regexMatch "^[0-9a-f]{40}$" (toString $version.revision)) }}
{{- fail (printf "%s: revision must be a full commit SHA" $path) }}
{{- end }}
{{- toYaml $version }}
{{- end }}
{{- end }}

{{/*
One line of "flags" as parameters of the service's chart, which has the flag in flagd's format. Takes "service", "flag" and
"state". A state that means nothing must stop everything: the flag would go on as before, without a word.
*/}}
{{- define "apps.flag" -}}
{{- $where := printf "%s: flag %s" .service .flag }}
{{- if not (regexMatch "^[a-z][a-z0-9-]*$" .flag) }}
{{- fail (printf "%s: a name has small letters, digits and hyphens only" $where) }}
{{- end }}
{{- $state := .state }}
{{- /* YAML reads on and off without quotes as true and false. */}}
{{- if kindIs "bool" $state }}
{{- $state = ternary "on" "off" $state }}
{{- end }}
{{- $default := "" }}
{{- $listed := "" }}
{{- $ids := list }}
{{- if has $state (list "on" "off") }}
{{- $default = $state }}
{{- else if and (kindIs "map" $state) (eq (len $state) 1) (or (hasKey $state "onFor") (hasKey $state "offFor")) }}
{{- $listed = hasKey $state "onFor" | ternary "on" "off" }}
{{- $default = hasKey $state "onFor" | ternary "off" "on" }}
{{- $ids = first (values $state) }}
{{- if not (and (kindIs "slice" $ids) $ids) }}
{{- fail (printf "%s: onFor and offFor take a list of organization ids" $where) }}
{{- end }}
{{- else }}
{{- fail (printf "%s must be on, off, { onFor: [ids] } or { offFor: [ids] }" $where) }}
{{- end }}
- { name: flags.{{ .flag }}.defaultVariant, value: {{ $default | quote }}, forceString: true }
{{- if $listed }}
- { name: "flags.{{ .flag }}.targeting.if[0].in[0].var", value: tenant, forceString: true }
{{- range $i, $id := $ids }}
{{- if not (regexMatch "^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$" (toString $id)) }}
{{- fail (printf "%s: %v is no organization id" $where $id) }}
{{- end }}
- { name: "flags.{{ $.flag }}.targeting.if[0].in[1][{{ $i }}]", value: {{ $id | quote }}, forceString: true }
{{- end }}
- { name: "flags.{{ .flag }}.targeting.if[1]", value: {{ $listed | quote }}, forceString: true }
{{- end }}
{{- end }}
