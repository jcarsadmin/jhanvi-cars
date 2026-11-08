{{/*
Common labels
*/}}
{{- define "jhanvi-cars.labels" -}}
app.kubernetes.io/name: jhanvi-cars
app.kubernetes.io/instance: {{ .Release.Name }}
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
Annotations shared by every Ingress in the ALB group (must be identical, or the
AWS Load Balancer Controller rejects the group). Input: .Values.ingress.alb
*/}}
{{- define "jhanvi-cars.albCommonAnnotations" -}}
alb.ingress.kubernetes.io/group.name: {{ .groupName | quote }}
alb.ingress.kubernetes.io/scheme: {{ .scheme | default "internet-facing" }}
alb.ingress.kubernetes.io/target-type: ip
alb.ingress.kubernetes.io/certificate-arn: {{ required "ingress.alb.certificateArn is required (terraform output acm_certificate_arn)" .certificateArn | quote }}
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
