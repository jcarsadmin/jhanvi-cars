{{/*
Common labels
*/}}
{{- define "jhanvi-cars.labels" -}}
app.kubernetes.io/name: jhanvi-cars
app.kubernetes.io/instance: {{ (.Values.global).instance | default .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version | replace "+" "_" }}
{{- end }}

{{/*
Service name
*/}}
{{- define "jhanvi-cars.serviceName" -}}
{{- printf "%s" .service -}}
{{- end }}

{{/*
Deploy layer filter. Returns "true" when a resource in <layer> should be rendered.
  deploy.layer: all   -> everything (Argo CD, plain helm)
  deploy.layer: pre   -> config, Postgres, Memcached, Services, Ingress, migration Jobs
  deploy.layer: apps  -> app Deployments only (api-gateway, services, frontend)
Spinnaker bakes the chart twice (pre, then apps) so migrations finish before pods roll.
Usage: if include "jhanvi-cars.inLayer" (list . "pre")
*/}}
{{- define "jhanvi-cars.inLayer" -}}
{{- $root := index . 0 -}}
{{- $layer := index . 1 -}}
{{- $want := "all" -}}
{{- if $root.Values.deploy -}}{{- $want = default "all" $root.Values.deploy.layer -}}{{- end -}}
{{- if or (eq $want "all") (eq $want $layer) -}}true{{- end -}}
{{- end }}
