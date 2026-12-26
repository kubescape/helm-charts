{{- define "sandboxGateway.enabled" -}}
{{- if eq .Values.capabilities.sandboxGateway "enable" }}true{{- end }}
{{- end }}

{{/* Per-pod netns upstream: only with the gateway on and sandboxGateway.netnsUpstream.enabled. */}}
{{- define "sandboxGateway.netnsUpstream" -}}
{{- if and (include "sandboxGateway.enabled" .) (dig "netnsUpstream" "enabled" false .Values.sandboxGateway) }}true{{- end }}
{{- end }}

{{/* node-agent runs the connector: with netnsUpstream on, or with keepConnector while the gateways roll off it. */}}
{{- define "sandboxGateway.netnsConnector" -}}
{{- if and (include "sandboxGateway.enabled" .) (or (dig "netnsUpstream" "enabled" false .Values.sandboxGateway) (dig "netnsUpstream" "keepConnector" false .Values.sandboxGateway)) }}true{{- end }}
{{- end }}

{{/* The release version "X.Y.Z" of an image whose version the chart can read, else "": the default repository
(a mirror or another build has versions of its own), and a tag "vX.Y.Z", with any "-suffix" (a release candidate)
or "@digest" dropped. Takes (list repository defaultRepository tag). */}}
{{- define "sandboxGateway.releaseVersion" -}}
{{- $repo := toString (index . 0) }}
{{- $tag := regexReplaceAll "@.*$" (toString (index . 2)) "" }}
{{- if and (eq $repo (index . 1)) (regexMatch "^v?[0-9]+\\.[0-9]+\\.[0-9]+([-+].*)?$" $tag) }}
{{- regexFind "[0-9]+\\.[0-9]+\\.[0-9]+" $tag }}
{{- end }}
{{- end }}

{{/* A drainctl that checks the redirect in shared-port mode: drainHelper.checksRedirect when set, else a release the
chart can read that is newer than v0.1.0. A tag it cannot read (a mirror, a dev build) is not assumed to: opt in. */}}
{{- define "sandboxGateway.drainctlChecksRedirect" -}}
{{- $set := .Values.sandboxGateway.drainHelper.checksRedirect }}
{{- if not (kindIs "invalid" $set) }}
{{- if $set }}true{{- end }}
{{- else }}
{{- $img := .Values.sandboxGateway.drainHelper.image }}
{{- $v := include "sandboxGateway.releaseVersion" (list $img.repository "quay.io/kubescape/sandbox-gateway-drainctl" $img.tag) }}
{{- if and $v (semverCompare ">0.1.0" $v) }}true{{- end }}
{{- end }}
{{- end }}

{{/* Whether the processor takes -listener-port and -ports-file: like drainctlChecksRedirect, for the processor image. */}}
{{- define "sandboxGateway.processorKnowsListener" -}}
{{- $set := .Values.sandboxGateway.processor.knowsListener }}
{{- if not (kindIs "invalid" $set) }}
{{- if $set }}true{{- end }}
{{- else }}
{{- $img := .Values.sandboxGateway.processor.image }}
{{- $v := include "sandboxGateway.releaseVersion" (list $img.repository "quay.io/kubescape/sandbox-gateway-processor" $img.tag) }}
{{- if and $v (semverCompare ">0.1.0" $v) }}true{{- end }}
{{- end }}
{{- end }}

{{/* The blue/green handoff: both handoff ports set. */}}
{{- define "sandboxGateway.handoff" -}}
{{- if and (include "sandboxGateway.enabled" .) .Values.sandboxGateway.handoffPort .Values.sandboxGateway.handoffHealthPort }}true{{- end }}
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
{{- $opVersion := include "sandboxGateway.releaseVersion" (list .Values.operator.image.repository "quay.io/kubescape/operator" .Values.operator.image.tag) }}
{{- if and $opVersion (semverCompare "<0.2.280" $opVersion) }}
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
{{- if and (include "sandboxGateway.netnsConnector" .) (ne (toString (dig "sandboxPolicy" "privateBuild" false (default dict .Values.nodeAgent))) "true") (regexMatch "^v?[0-9]+\\.[0-9]+\\.[0-9]+$" $naTag) (semverCompare "<0.3.488" $naTag) }}
{{- fail (printf "sandboxGateway.netnsUpstream.enabled (or keepConnector) requires a node-agent image with netns-connector, newer than v0.3.487 (got nodeAgent.image.tag %s; a build versioned on its own line sets nodeAgent.sandboxPolicy.privateBuild)" (toString .Values.nodeAgent.image.tag)) }}
{{- end }}
{{- if and (include "sandboxGateway.netnsConnector" .) (not (fromYaml (include "components" .)).nodeAgent.enabled) }}
{{- fail "sandboxGateway.netnsUpstream.enabled (or keepConnector) requires node-agent, which runs the connector: enable one of the capabilities that deploy it (relevancy, runtimeObservability, networkPolicyService, runtimeDetection, malwareDetection, nodeProfileService, seccompProfileService, sandboxSeccomp)" }}
{{- end }}
{{- if and (include "sandboxGateway.netnsConnector" .) (not (dig "sandboxPolicy" "enabled" false (default dict .Values.nodeAgent))) }}
{{- fail "sandboxGateway.netnsUpstream.enabled (or keepConnector) requires nodeAgent.sandboxPolicy.enabled (node-agent guards the connector only with it)" }}
{{- end }}
{{- if and (include "sandboxGateway.netnsConnector" .) (not (dig "netnsUpstream" "connector" "resources" "limits" "memory" "" $gw)) }}
{{- fail "sandboxGateway.netnsUpstream.connector.resources.limits.memory is required (every upstream socket's buffers are charged to the connector)" }}
{{- end }}
{{- if and (eq (toString $gw.updateStrategy.maxSurge) "0") (eq (toString $gw.updateStrategy.maxUnavailable) "0") }}
{{- fail "sandboxGateway.updateStrategy: maxSurge and maxUnavailable cannot both be 0 (surge: maxSurge 1, maxUnavailable 0; in place: maxSurge 0, maxUnavailable 1)" }}
{{- end }}
{{- $ports := list (int $gw.listenerPort) (int $gw.healthPort) }}
{{- if or $gw.handoffPort $gw.handoffHealthPort }}
{{- $ports = concat $ports (list (int $gw.handoffPort) (int $gw.handoffHealthPort)) }}
{{- end }}
{{- range $ports }}
{{- if or (lt . 1) (gt . 65535) }}
{{- fail (printf "sandboxGateway ports must be port numbers (handoffPort and handoffHealthPort both set, or both 0), got %v" $ports) }}
{{- end }}
{{- end }}
{{- if ne (len $ports) (len (uniq $ports)) }}
{{- fail (printf "sandboxGateway listenerPort, healthPort, handoffPort and handoffHealthPort must differ, got %v" $ports) }}
{{- end }}
{{- if include "sandboxGateway.handoff" $ }}
{{- /* The newest releases without the handoff: a node-agent that never moves its redirect leaves the new gateway pod
unready, so every gateway rollout stalls; an operator without gatewayHandoffPort leaves it to mesh sidecars. */}}
{{- $images := list
  (list "sandboxGateway.nodeController.image.tag" $gw.nodeController.image "quay.io/kubescape/sandbox-gateway-node-controller" "0.1.0" "drainctl color, --ports-file")
  (list "sandboxGateway.drainHelper.image.tag" $gw.drainHelper.image "quay.io/kubescape/sandbox-gateway-drainctl" "0.1.0" "drainctl color, --ports-file")
  (list "nodeAgent.image.tag" $.Values.nodeAgent.image "quay.io/kubescape/node-agent" "0.3.487" "it moves the redirect between the two pairs")
  (list "operator.image.tag" $.Values.operator.image "quay.io/kubescape/operator" "0.2.307" "it excludes handoffPort from mesh sidecars") }}
{{- range $images }}
{{- $img := index . 1 }}
{{- $v := include "sandboxGateway.releaseVersion" (list $img.repository (index . 2) $img.tag) }}
{{- if and $v (semverCompare (printf "<=%s" (index . 3)) $v) }}
{{- fail (printf "sandboxGateway.handoffPort needs %s newer than v%s (%s), got %s; set handoffPort and handoffHealthPort to 0 for the shared-port upgrade" (index . 0) (index . 3) (index . 4) (toString $img.tag)) }}
{{- end }}
{{- end }}
{{- if ne (int $gw.trustWebhook.handoffPort) (int $gw.handoffPort) }}
{{- fail (printf "sandboxGateway.handoffPort %v needs sandboxGateway.trustWebhook.handoffPort set to the same port first: set it one upgrade before the handoff, and recreate meshed sandboxed pods, so their sidecars never capture the handoff port" $gw.handoffPort) }}
{{- end }}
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
