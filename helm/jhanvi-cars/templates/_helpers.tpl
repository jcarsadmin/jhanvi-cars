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
  deploy.layer: all   -> everything (plain helm / helm template)
  deploy.layer: init  -> Namespace, ConfigMaps, ExternalSecrets, RDS Service + db-init Job
  deploy.layer: pre   -> Postgres (in-cluster), Memcached, Services, Ingress, migration Jobs
  deploy.layer: apps  -> app Deployments, PDBs, HPAs
Spinnaker bakes and deploys the chart three times (init, pre, apps) and waits after each,
so secrets and DB roles exist before migrations, and migrations finish before pods roll.
Usage: if include "jhanvi-cars.inLayer" (list . "pre")
*/}}
{{- define "jhanvi-cars.inLayer" -}}
{{- $root := index . 0 -}}
{{- $layer := index . 1 -}}
{{- $want := "all" -}}
{{- if $root.Values.deploy -}}{{- $want = default "all" $root.Values.deploy.layer -}}{{- end -}}
{{- if or (eq $want "all") (eq $want $layer) -}}true{{- end -}}
{{- end }}

{{/*
Annotations shared by every Ingress in the ALB group (must be identical, or the
AWS Load Balancer Controller rejects the group). Input: .Values.ingress.alb
*/}}
{{- define "jhanvi-cars.albCommonAnnotations" -}}
alb.ingress.kubernetes.io/group.name: {{ .groupName | quote }}
alb.ingress.kubernetes.io/scheme: {{ .scheme | default "internet-facing" }}
alb.ingress.kubernetes.io/target-type: ip
{{- /* No ARN = the controller finds the ACM certificate for the Ingress hosts itself,
       so nothing here changes when the certificate is re-created. */}}
{{- with .certificateArn }}
alb.ingress.kubernetes.io/certificate-arn: {{ . | quote }}
{{- end }}
alb.ingress.kubernetes.io/listen-ports: '[{"HTTP": 80}, {"HTTPS": 443}]'
alb.ingress.kubernetes.io/ssl-redirect: "443"
alb.ingress.kubernetes.io/ssl-policy: {{ .sslPolicy | default "ELBSecurityPolicy-TLS13-1-2-2021-06" }}
alb.ingress.kubernetes.io/load-balancer-attributes: {{ .loadBalancerAttributes | default "routing.http.drop_invalid_header_fields.enabled=true,idle_timeout.timeout_seconds=60" | quote }}
alb.ingress.kubernetes.io/healthcheck-interval-seconds: "15"
alb.ingress.kubernetes.io/healthy-threshold-count: "2"
{{- with .wafAclArn }}
alb.ingress.kubernetes.io/wafv2-acl-arn: {{ . | quote }}
{{- end }}
{{- end }}
