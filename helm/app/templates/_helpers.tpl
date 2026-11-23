{{/* Labels shared by every object */}}
{{- define "msh.labels" -}}
app.kubernetes.io/part-of: mini-status-hub
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end }}

{{/* Selector labels for one component: include "msh.selector" (list . "api") */}}
{{- define "msh.selector" -}}
app.kubernetes.io/name: {{ index . 1 }}
app.kubernetes.io/instance: {{ (index . 0).Release.Name }}
{{- end }}

{{/* Full image name: include "msh.image" (list . "api") */}}
{{- define "msh.image" -}}
{{- $root := index . 0 -}}
{{- $svc := index . 1 -}}
{{- printf "%s/%s/%s:%s" $root.Values.image.registry $root.Values.image.project $svc (index $root.Values $svc).image.tag -}}
{{- end }}

{{/* Security settings for the app containers (non-root, read-only filesystem) */}}
{{- define "msh.containerSecurity" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: ["ALL"]
{{- end }}
