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
Usage: include "kubescape-operator.registryEgressRule" (dict "Values" .Values "extra" (list ...addresses))
*/ -}}
{{- define "kubescape-operator.registryEgressRule" -}}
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
{{- with without ($ports | uniq | sortAlpha) "443" -}}
- ports:
  {{- range . }}
    - port: {{ . }}
      protocol: TCP
  {{- end }}
{{- end -}}
{{- end -}}
