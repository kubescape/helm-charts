{{- define "no_proxy_envar_list" -}}
    {{- /* Go treats a trailing wildcard literally. List both API names without bypassing every Service. */ -}}
    {{ .Values.kubescape.name }},{{ .Values.kubevuln.name }},{{ .Values.nodeAgent.name }},{{ .Values.operator.name }},kubernetes.default.svc,kubernetes.default.svc.cluster.local,$(KUBERNETES_SERVICE_HOST)
    {{- if ne .Values.global.noProxy "" -}}
        ,{{- .Values.global.noProxy -}}
    {{- end -}}
{{- end -}}
