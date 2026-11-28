{{/*
Expand the name of the chart.
*/}}
{{- define "notes-chart.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "notes-chart.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "notes-chart.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "notes-chart.labels" -}}
helm.sh/chart: {{ include "notes-chart.chart" . }}
{{ include "notes-chart.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "notes-chart.selectorLabels" -}}
app.kubernetes.io/name: {{ include "notes-chart.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "notes-chart.serviceAccountName" -}}
{{- $default := (include "notes-chart.fullname" .) }}
{{- with .Values.serviceAccount }}
{{- if .create }}
{{- default $default .name }}
{{- else }}
{{- default "default" .name }}
{{- end }}
{{- end }}
{{- end }}

{{/*
In-cluster MongoDB URI built from admin credentials and the mongo-service Service.
Usage: include "notes-chart.mongoUri" (dict "root" $ "auth" .Values.mongoSecrets)
*/}}
{{- define "notes-chart.mongoUri" -}}
{{- $svc := "mongo-service" -}}
{{- printf "mongodb://%s:%s@%s:27017/?authSource=admin" (.auth.meConfigMongodbAdminusername | urlquery) (.auth.meConfigMongodbAdminpassword | urlquery) $svc -}}
{{- end }}

{{/*
Name of a Secret: the externally managed one if existingSecret is set, else the chart-created one.
Usage: include "notes-chart.secretName" (dict "root" $ "values" .Values.apiSecrets "suffix" "api-secrets")
*/}}
{{- define "notes-chart.secretName" -}}
{{- if .values.existingSecret -}}
{{- .values.existingSecret -}}
{{- else -}}
{{- printf "%s-%s" (include "notes-chart.fullname" .root) .suffix -}}
{{- end -}}
{{- end }}
