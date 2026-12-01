{{/*
F3 MVP: RBAC-authorized uninstall lift of the exec restart fence (off by default).
Only the transient pre-delete hook ServiceAccount can create the cluster-scoped
FenceRetirement request <namespace>.<release>. node-agent reads it, binds it to this
install (namespace UID, DaemonSet UID, the release revision in <release>-fence-release)
and only then retires its node's fence. Each node retires independently, before it
reports Retired (that report can fail), and retirement is never rolled back: a failed
hook can leave some or all nodes retired, and a node reporting Failed (or nothing) is in
an unknown state. Deleting the request after a failure is best effort; the hook Job and
its log (the per-node results) are kept.
*/}}

{{/*
Interface with node-agent (the retire consumer and the fence-retire-hook subcommand).
Every name node-agent must agree on is here, in one place.
*/}}
{{- define "fenceRetirement.interface" -}}
agentEnvRequestName: FENCE_RETIREMENT_NAME
agentEnvReleaseName: FENCE_RELEASE_NAME
hookEnvRequestName: FENCE_RETIREMENT_NAME
hookEnvReleaseName: FENCE_RELEASE_NAME
hookEnvReleaseNamespace: FENCE_RELEASE_NAMESPACE
hookEnvReleaseRevision: RELEASE_REVISION
hookCommand: ["/usr/bin/node-agent", "fence-retire-hook"]
hookUser: 65532
revisionKey: releaseRevision
daemonSetName: node-agent
{{- end -}}

{{/*
Paths the designated agent reads (IG restartfence internal/fenceretire): the projected enrollment
(designated_enrollment_linux.go projectedEnrollmentPath) and the host authority directory, opened from "/"
component by component and required to be on a read-only mount (enrollment_anchor_linux.go).
*/}}
{{- define "fenceRetirement.enrollmentPaths" -}}
enrollmentDir: /var/run/kubescape-fence-retirement
enrollmentFile: enrollment.json
authorityDir: /etc/kubescape/fence-retirement
{{- end -}}

{{/*
"true" when fence retirement is enabled and its render-time guards hold, "" when it is
off. Fails rendering for every unsupported combination. Needs .Values and .Release.
*/}}
{{- define "fenceRetirement.enabled" -}}
{{- $sandbox := .Values.nodeAgent.sandboxPolicy | default dict -}}
{{- $s := index $sandbox "fenceRetirement" | default dict -}}
{{- if not (kindIs "map" $s) -}}
  {{- fail "fenceRetirement must be a map" -}}
{{- end -}}
{{- $enabled := index $s "enabled" | default false -}}
{{- if not (kindIs "bool" $enabled) -}}
  {{- fail "fenceRetirement.enabled must be a Boolean" -}}
{{- end -}}
{{- if $enabled -}}
  {{- $i := fromYaml (include "fenceRetirement.interface" .) -}}
  {{- if not (and (kindIs "bool" $sandbox.enabled) $sandbox.enabled) -}}
    {{- fail "fenceRetirement requires sandboxPolicy.enabled" -}}
  {{- end -}}
  {{- if .Values.nodeAgent.multipleDaemonSets.enabled -}}
    {{- fail "fenceRetirement cannot be used with nodeAgent.multipleDaemonSets.enabled: the uninstall hook covers only the single node-agent DaemonSet" -}}
  {{- end -}}
  {{- if .Values.nodeAgent.autoscaler.enabled -}}
    {{- fail "fenceRetirement cannot be used with nodeAgent.autoscaler.enabled: the uninstall hook covers only the single node-agent DaemonSet" -}}
  {{- end -}}
  {{- if .Values.capabilities.testing.nodeAgentMultiplication.enabled -}}
    {{- fail "fenceRetirement cannot be used with capabilities.testing.nodeAgentMultiplication.enabled: node-agent must run as the node-agent DaemonSet" -}}
  {{- end -}}
  {{- if ne .Values.nodeAgent.name $i.daemonSetName -}}
    {{- fail (printf "fenceRetirement requires nodeAgent.name %s" $i.daemonSetName) -}}
  {{- end -}}
  {{- if ne .Values.ksNamespace .Release.Namespace -}}
    {{- fail "fenceRetirement requires ksNamespace to equal the release namespace" -}}
  {{- end -}}
  {{- if not (and (kindIs "bool" (index $s "fenceBuild")) (index $s "fenceBuild")) -}}
    {{- fail "fenceRetirement requires nodeAgent.sandboxPolicy.fenceRetirement.fenceBuild: true, declaring that nodeAgent.image is the designated exec-fence build of node-agent" -}}
  {{- end -}}
  {{- $cm := index $s "enrollmentConfigMap" -}}
  {{- if not (and (kindIs "string" $cm) (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$" (toString $cm)) (le (len (toString $cm)) 253)) -}}
    {{- fail "fenceRetirement requires nodeAgent.sandboxPolicy.fenceRetirement.enrollmentConfigMap: the name of the node enrollment ConfigMap" -}}
  {{- end -}}
  {{- $selector := index $sandbox "fenceSelector" | default dict -}}
  {{- if and (kindIs "map" $selector) (eq (index $selector "enabled") true) -}}
    {{- fail "fenceRetirement cannot be used with fenceSelector: both mount the fence enrollment paths" -}}
  {{- end -}}
  {{- if gt (len .Release.Name) 50 -}}
    {{- fail "fenceRetirement requires a release name of at most 50 characters" -}}
  {{- end -}}
  {{- $repo := toString .Values.nodeAgent.image.repository -}}
  {{- $tag := toString .Values.nodeAgent.image.tag -}}
  {{- if not (and (regexMatch "^[a-z0-9][a-z0-9._:/-]*$" $repo) (regexMatch "^[A-Za-z0-9_][A-Za-z0-9_.-]*@sha256:[a-f0-9]{64}$" $tag)) -}}
    {{- fail "fenceRetirement requires a digest-pinned node-agent image: nodeAgent.image.tag must have the form <tag>@sha256:<64 lowercase hex characters>" -}}
  {{- end -}}
true
{{- end -}}
{{- end -}}

{{/* Object names (design section 1.3). Needs .Values and .Release. */}}
{{- define "fenceRetirement.names" -}}
{{- $i := fromYaml (include "fenceRetirement.interface" .) -}}
request: {{ printf "%s.%s" .Release.Namespace .Release.Name | quote }}
release: {{ .Release.Name | quote }}
namespace: {{ .Release.Namespace | quote }}
account: {{ printf "%s-fence-retire" .Release.Name | quote }}
clusterRole: {{ printf "%s:%s:fence-retire-hook" .Release.Namespace .Release.Name | quote }}
role: {{ printf "%s-fence-retire" .Release.Name | quote }}
job: {{ printf "%s-fence-retire" .Release.Name | quote }}
configMap: {{ printf "%s-fence-release" .Release.Name | quote }}
daemonSet: {{ $i.daemonSetName | quote }}
enrollmentConfigMap: {{ .Values.nodeAgent.sandboxPolicy.fenceRetirement.enrollmentConfigMap | quote }}
{{- end -}}

{{/* node-agent env: static per release, so an upgrade does not roll the DaemonSet. */}}
{{- define "fenceRetirement.agentEnv" -}}
{{- if include "fenceRetirement.enabled" . }}
{{- $i := fromYaml (include "fenceRetirement.interface" .) }}
{{- $n := fromYaml (include "fenceRetirement.names" .) }}
- name: {{ $i.agentEnvRequestName }}
  value: {{ $n.request | quote }}
- name: {{ $i.agentEnvReleaseName }}
  value: {{ $n.release | quote }}
{{- end }}
{{- end -}}

{{/* node-agent ClusterRole rules (row 5): read and status-patch of the one request; no write of the main resource. */}}
{{- define "fenceRetirement.agentRules" -}}
{{- if include "fenceRetirement.enabled" . }}
{{- $n := fromYaml (include "fenceRetirement.names" .) }}
- apiGroups: ["kubescape.io"]
  resources: ["fenceretirements"]
  resourceNames: [{{ $n.request | quote }}]
  verbs: ["get", "list", "watch"]
- apiGroups: ["kubescape.io"]
  resources: ["fenceretirements/status"]
  resourceNames: [{{ $n.request | quote }}]
  verbs: ["patch"]
{{- end }}
{{- end -}}

{{/* node-agent mounts: the enrollment ConfigMap (projected, read-only) and the host authority directory (read-only). */}}
{{- define "fenceRetirement.agentVolumeMounts" -}}
{{- if include "fenceRetirement.enabled" . }}
{{- $p := fromYaml (include "fenceRetirement.enrollmentPaths" .) }}
- name: fence-retirement-authority
  mountPath: {{ $p.authorityDir }}
  readOnly: true
- name: fence-retirement-enrollment
  mountPath: {{ $p.enrollmentDir }}
  readOnly: true
{{- end }}
{{- end -}}

{{- define "fenceRetirement.agentVolumes" -}}
{{- if include "fenceRetirement.enabled" . }}
{{- $p := fromYaml (include "fenceRetirement.enrollmentPaths" .) }}
{{- $n := fromYaml (include "fenceRetirement.names" .) }}
- name: fence-retirement-authority
  hostPath:
    path: {{ $p.authorityDir }}
    type: Directory
- name: fence-retirement-enrollment
  projected:
    defaultMode: 0440
    sources:
      - configMap:
          name: {{ $n.enrollmentConfigMap | quote }}
          optional: false
          items:
            - key: {{ $p.enrollmentFile }}
              path: {{ $p.enrollmentFile }}
{{- end }}
{{- end -}}

{{/* Hook annotations. The weight -10 identity and RBAC carry hook-succeeded: Helm v3.22.1 deletes them once they completed, also when the weight 0 Job then fails while watched (the failed Job is kept: it has no hook-failed). hook-failed covers their own failure; if the Job cannot even be created they stay, and before-hook-creation replaces them on the next attempt. */}}
{{- define "fenceRetirement.hookAnnotations" -}}
helm.sh/hook: pre-delete
helm.sh/hook-weight: {{ . | quote }}
{{- if eq . "-10" }}
helm.sh/hook-delete-policy: before-hook-creation,hook-succeeded,hook-failed
{{- else }}
helm.sh/hook-delete-policy: before-hook-creation,hook-succeeded
{{- end }}
{{- end -}}
