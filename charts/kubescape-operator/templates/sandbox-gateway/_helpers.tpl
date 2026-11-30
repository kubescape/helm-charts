{{- define "sandboxGateway.enabled" -}}
{{- if eq .Values.capabilities.sandboxGateway "enable" }}true{{- end }}
{{- end }}

{{/* Fails rendering on a setting the gateway cannot run with. */}}
{{- define "sandboxGateway.validate" -}}
{{- if include "sandboxGateway.enabled" . }}
{{- if ne .Values.capabilities.admissionController "enable" }}
{{- fail "capabilities.sandboxGateway requires capabilities.admissionController: enable (the operator's admission server serves the sandbox-gateway trust webhook with its certificate)" }}
{{- end }}
{{- if eq (include "kubescape.certificates.strategy" .) "initContainer" }}
{{- fail "capabilities.sandboxGateway requires certificates.strategy: template (the initContainer strategy patches the caBundle of the validating webhook only, so the sandbox-gateway trust webhook would never be called)" }}
{{- end }}
{{- if semverCompare "<1.30.0-0" .Capabilities.KubeVersion.Version }}
{{- fail (printf "capabilities.sandboxGateway requires Kubernetes 1.30 or later (the gateway's preStop sleep action), got %s" .Capabilities.KubeVersion.Version) }}
{{- end }}
{{- range $name := list "nodeController" "processor" "drainHelper" }}
{{- if not (toString (get (get $.Values.sandboxGateway $name) "image").tag) }}
{{- fail (printf "sandboxGateway.%s.image.tag is required when capabilities.sandboxGateway is enabled" $name) }}
{{- end }}
{{- end }}
{{- if not (regexMatch "^[^/]+/[^/]+$" .Values.sandboxGateway.dnsService) }}
{{- fail (printf "sandboxGateway.dnsService must be <namespace>/<name>, got %q" .Values.sandboxGateway.dnsService) }}
{{- end }}
{{- if lt (int .Values.sandboxGateway.drainSeconds) 1 }}
{{- fail "sandboxGateway.drainSeconds must be a positive number of seconds" }}
{{- end }}
{{- end }}
{{- end }}

{{- define "sandboxGateway.drainSeconds" -}}
{{- .Values.sandboxGateway.drainSeconds | int }}
{{- end }}

{{/* Label selector of the gateway pods, for node-agent's outbound limit. */}}
{{- define "sandboxGateway.podSelector" -}}
app.kubernetes.io/component={{ .Values.sandboxGateway.name }},app.kubernetes.io/instance={{ .Release.Name }}
{{- end }}

{{/* What the gateway pods may reach past node-agent's outbound limit, as a JSON list. */}}
{{- define "sandboxGateway.allowedDestinations" -}}
{{- $limit := .Values.sandboxGateway.outboundLimit }}
{{- $dns := default list $limit.dnsDestinations }}
{{- if not $dns }}
{{- $ns := splitList "/" .Values.sandboxGateway.dnsService | first }}
{{- $name := splitList "/" .Values.sandboxGateway.dnsService | last }}
{{- $svc := lookup "v1" "Service" $ns $name }}
{{- with (dig "spec" "clusterIP" "" $svc) }}
{{- if contains ":" . }}
{{- $dns = list (printf "[%s]:53" .) }}
{{- else if ne . "None" }}
{{- $dns = list (printf "%s:53" .) }}
{{- end }}
{{- end }}
{{- end }}
{{- $all := concat $dns (default list $limit.otlpDestinations) (default list $limit.extraDestinations) }}
{{- if $all }}{{ $all | toJson }}{{ else }}[]{{ end }}
{{- end }}
