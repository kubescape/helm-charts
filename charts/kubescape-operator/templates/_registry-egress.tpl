{{- /*
Port of a registry or URL address ("host", "host:port" or "scheme://host[:port]/path").
Without a port it is 80 for http:// or insecure, else 443.
Usage: include "kubescape-operator.addressPort" (dict "address" $address "insecure" $insecure)
*/ -}}
{{- define "kubescape-operator.addressPort" -}}
{{- $address := .address | default "" | toString -}}
{{- $host := first (regexSplit "[/?#]" (regexReplaceAll "^[a-zA-Z]+://" $address "") 2) -}}
{{- if regexMatch ":[0-9]+$" $host -}}
{{- regexFind "[0-9]+$" $host | atoi -}}
{{- else if or .insecure (hasPrefix "http://" (lower $address)) -}}
80
{{- else -}}
443
{{- end -}}
{{- end -}}

{{- /*
Egress rule for the configured registries that do not listen on 443, which is open anyway.
Only to the peers in global.networkPolicy.registryEgressTo, and no rule without them: a rule
that has ports but no peers would open those ports to every destination, also when another rule
pins one of them (apiServerIP, httpsProxyIP, the metadata address).
Usage: include "kubescape-operator.registryEgressRule" (dict "Values" .Values "extra" (list ...addresses))
*/ -}}
{{- define "kubescape-operator.registryEgressRule" -}}
{{- $peers := .Values.global.networkPolicy.registryEgressTo | default list -}}
{{- $_ := include "kubescape-operator.validateIngressPeers" (dict "peers" $peers "path" "global.networkPolicy.registryEgressTo") -}}
{{- $ports := list -}}
{{- range ((.Values.imageScanning).privateRegistries).credentials | default list -}}
{{- if .registry -}}
{{- $ports = append $ports (include "kubescape-operator.addressPort" (dict "address" .registry "insecure" .insecure)) -}}
{{- end -}}
{{- end -}}
{{- range .extra | default list -}}
{{- if . -}}
{{- $ports = append $ports (include "kubescape-operator.addressPort" (dict "address" .)) -}}
{{- end -}}
{{- end -}}
{{- $ports = without ($ports | uniq | sortAlpha) "443" -}}
{{- if and $peers $ports -}}
- ports:
  {{- range $ports }}
    - port: {{ . }}
      protocol: TCP
  {{- end }}
  to:
    {{- toYaml $peers | nindent 4 }}
{{- end -}}
{{- end -}}
