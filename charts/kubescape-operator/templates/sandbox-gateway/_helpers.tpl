{{- define "sandboxGateway.enabled" -}}
{{- if eq .Values.capabilities.sandboxGateway "enable" }}true{{- end }}
{{- end }}

{{/* Per-pod netns upstream: only with the gateway on and sandboxGateway.netnsUpstream.enabled. */}}
{{- define "sandboxGateway.netnsUpstream" -}}
{{- if and (include "sandboxGateway.enabled" .) (dig "netnsUpstream" "enabled" false .Values.sandboxGateway) }}true{{- end }}
{{- end }}

{{/* Directory of <pod IP> links to the pods' network namespaces; node-agent writes it, the gateway reads it. */}}
{{- define "sandboxGateway.netnsLinkDir" -}}
/run/kubescape-sandbox/netns
{{- end }}

{{/* The netns connector's socket directory: root-owned, written by node-agent's connector only. */}}
{{- define "sandboxGateway.netnsConnectorDir" -}}
/run/kubescape-sandbox-connector
{{- end }}

{{/* node-agent's redirect pin directory on the host bpffs; the processor mounts only it. */}}
{{- define "sandboxGateway.pinDir" -}}
/sys/fs/bpf/kubescape-sandbox/http
{{- end }}

{{/* The processor's group: node-agent gives it read on conns and bindings and the lookup socket. */}}
{{- define "sandboxGateway.processorGID" -}}
65532
{{- end }}

{{/* The operator's trust ConfigMap; node-agent and the operator use this fixed name. */}}
{{- define "sandboxGateway.trustConfigMap" -}}
sandbox-gateway-trust
{{- end }}

{{/* The operator's root CA Secret, by its fixed name. */}}
{{- define "sandboxGateway.rootSecret" -}}
sandbox-gateway-root-ca
{{- end }}

{{/* The processor's extra env: node-agent's OTEL_EVENTS_* entries (the ARMO exporter reads them as node-agent does), then sandboxGateway.processor.env, which wins by name. */}}
{{- define "sandboxGateway.processorEnv" -}}
{{- $own := default list .Values.sandboxGateway.processor.env }}
{{- $names := list }}
{{- range $own }}{{ $names = append $names .name }}{{ end }}
{{- $env := list }}
{{- range (default list .Values.nodeAgent.env) }}
{{- if and (hasPrefix "OTEL_EVENTS_" (toString .name)) (not (has .name $names)) }}
{{- $env = append $env . }}
{{- end }}
{{- end }}
{{- concat $env $own | toYaml }}
{{- end }}

{{/* "true" when the processor env sets an events endpoint: the ARMO processor then uploads with the access key. */}}
{{- define "sandboxGateway.processorUploads" -}}
{{- range . }}
{{- if and (eq (toString .name) "OTEL_EVENTS_EXPORTER_ENDPOINT") (or .valueFrom (ne (toString (default "" .value)) "")) }}true{{- end }}
{{- end }}
{{- end }}

{{/* Fails rendering on a setting the gateway cannot run with. */}}
{{- define "sandboxGateway.validate" -}}
{{- if include "sandboxGateway.enabled" . }}
{{- $gw := .Values.sandboxGateway }}
{{- if ne .Values.capabilities.operator "enable" }}
{{- fail "capabilities.sandboxGateway requires capabilities.operator: enable (the operator serves the trust webhook and signs the node controllers' intermediates)" }}
{{- end }}
{{- $opTag := regexReplaceAll "@.*$" (toString .Values.operator.image.tag) "" }}
{{- if and (regexMatch "^v?[0-9]+\\.[0-9]+\\.[0-9]+$" $opTag) (semverCompare "<0.2.280" $opTag) }}
{{- fail (printf "capabilities.sandboxGateway requires an operator image with the gateway issuer and trust webhook, newer than v0.2.279 (got operator.image.tag %s)" (toString .Values.operator.image.tag)) }}
{{- end }}
{{- if ne .Values.capabilities.admissionController "enable" }}
{{- fail "capabilities.sandboxGateway requires capabilities.admissionController: enable (the operator's admission server serves the sandbox-gateway trust webhook with its certificate)" }}
{{- end }}
{{- if eq (include "kubescape.certificates.strategy" .) "initContainer" }}
{{- fail "capabilities.sandboxGateway requires certificates.strategy: template (the initContainer strategy patches the caBundle of the validating webhook only, so the sandbox-gateway trust webhook would never be called)" }}
{{- end }}
{{- if semverCompare "<1.30.0-0" .Capabilities.KubeVersion.Version }}
{{- fail (printf "capabilities.sandboxGateway requires Kubernetes 1.30 or later (the gateway's preStop sleep action), got %s" .Capabilities.KubeVersion.Version) }}
{{- end }}
{{- if and (dig "netnsUpstream" "enabled" false $gw) (eq $gw.envoy.image.repository "envoyproxy/envoy") }}
{{- fail "sandboxGateway.netnsUpstream.enabled requires sandboxGateway.envoy.image to be the custom gateway Envoy image (with the netns shim), not stock envoyproxy/envoy" }}
{{- end }}
{{- range $name := list "nodeController" "processor" "drainHelper" }}
{{- if empty (get (get $gw $name) "image").tag }}
{{- fail (printf "sandboxGateway.%s.image.tag is required when capabilities.sandboxGateway is enabled" $name) }}
{{- end }}
{{- end }}
{{- if not (dig "limits" "memory" "" (default dict $gw.envoy.resources)) }}
{{- fail "sandboxGateway.envoy.resources.limits.memory is required (Envoy's heap limit is set from it at start)" }}
{{- end }}
{{- $naTag := regexReplaceAll "-.*$" (regexReplaceAll "@.*$" (toString .Values.nodeAgent.image.tag) "") "" }}
{{- /* Any repository (a mirror of a kubescape release has no netns-connector before it); a build versioned
     on its own line opts out with nodeAgent.sandboxPolicy.privateBuild. */}}
{{- if and (dig "netnsUpstream" "enabled" false $gw) (ne (toString (dig "sandboxPolicy" "privateBuild" false (default dict .Values.nodeAgent))) "true") (regexMatch "^v?[0-9]+\\.[0-9]+\\.[0-9]+$" $naTag) (semverCompare "<0.3.488" $naTag) }}
{{- fail (printf "sandboxGateway.netnsUpstream.enabled requires a node-agent image with netns-connector, newer than v0.3.487 (got nodeAgent.image.tag %s; a build versioned on its own line sets nodeAgent.sandboxPolicy.privateBuild)" (toString .Values.nodeAgent.image.tag)) }}
{{- end }}
{{- if and (dig "netnsUpstream" "enabled" false $gw) (not (fromYaml (include "components" .)).nodeAgent.enabled) }}
{{- fail "sandboxGateway.netnsUpstream.enabled requires node-agent, which runs the connector: enable one of the capabilities that deploy it (relevancy, runtimeObservability, networkPolicyService, runtimeDetection, malwareDetection, nodeProfileService, seccompProfileService, sandboxSeccomp)" }}
{{- end }}
{{- if and (dig "netnsUpstream" "enabled" false $gw) (not (dig "sandboxPolicy" "enabled" false (default dict .Values.nodeAgent))) }}
{{- fail "sandboxGateway.netnsUpstream.enabled requires nodeAgent.sandboxPolicy.enabled (node-agent guards the connector only with it)" }}
{{- end }}
{{- if and (dig "netnsUpstream" "enabled" false $gw) (not (dig "netnsUpstream" "connector" "resources" "limits" "memory" "" $gw)) }}
{{- fail "sandboxGateway.netnsUpstream.connector.resources.limits.memory is required (every upstream socket's buffers are charged to the connector)" }}
{{- end }}
{{- if and (eq (toString $gw.updateStrategy.maxSurge) "0") (eq (toString $gw.updateStrategy.maxUnavailable) "0") }}
{{- fail "sandboxGateway.updateStrategy: maxSurge and maxUnavailable cannot both be 0 (surge: maxSurge 1, maxUnavailable 0; in place: maxSurge 0, maxUnavailable 1)" }}
{{- end }}
{{- if lt (int $gw.drainSeconds) 1 }}
{{- fail "sandboxGateway.drainSeconds must be a positive number of seconds" }}
{{- end }}
{{- if or (lt (int $gw.issuer.port) 1) (gt (int $gw.issuer.port) 65535) }}
{{- fail (printf "sandboxGateway.issuer.port must be a port number, got %v" $gw.issuer.port) }}
{{- end }}
{{- with $gw.captureConfig.reportReceiverUrl }}
{{- if not (regexMatch "^https://[^/?#]+" .) }}
{{- fail (printf "sandboxGateway.captureConfig.reportReceiverUrl must be an https URL with a host, got %q (the access key is sent with each download)" .) }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}

{{- define "sandboxGateway.drainSeconds" -}}
{{- .Values.sandboxGateway.drainSeconds | int }}
{{- end }}

{{/* Base URL of the operator's intermediate signing endpoint. */}}
{{- define "sandboxGateway.issuerURL" -}}
https://{{ .Values.operator.name }}.{{ .Values.ksNamespace }}.svc:{{ .Values.sandboxGateway.issuer.port | int }}
{{- end }}

{{/* Label selector of the gateway pods, for node-agent's outbound limit. */}}
{{- define "sandboxGateway.podSelector" -}}
app.kubernetes.io/component={{ .Values.sandboxGateway.name }},app.kubernetes.io/instance={{ .Release.Name }}
{{- end }}

{{/*
The Envoy bootstrap and run-envoy.sh ConfigMap, named per content: a pod keeps the files of its own
generation (a container restart during a rollout or rollback runs the script its image and mounts
were rendered for), never a newer generation's live update.
*/}}
{{- define "sandboxGateway.envoyConfigName" -}}
{{- $sum := print (.Files.Get "assets/sandbox-gateway-envoy.yaml") (.Files.Get "assets/sandbox-gateway-run-envoy.sh") | sha256sum | trunc 10 -}}
{{- printf "%s-envoy-%s" .Values.sandboxGateway.name $sum -}}
{{- end -}}
