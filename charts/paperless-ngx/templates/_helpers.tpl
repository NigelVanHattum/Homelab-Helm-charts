{{/*
Expand the name of the chart.
*/}}
{{- define "paperless-ngx.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "paperless-ngx.fullname" -}}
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
{{- define "paperless-ngx.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "paperless-ngx.labels" -}}
helm.sh/chart: {{ include "paperless-ngx.chart" . }}
{{ include "paperless-ngx.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "paperless-ngx.selectorLabels" -}}
app.kubernetes.io/name: {{ include "paperless-ngx.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Create the name of the service account to use
*/}}

{{/*
Name of the Secret every sensitive env var is read from: the external one when
paperless.existingSecret is set, otherwise the Secret this chart renders.
*/}}
{{- define "paperless-ngx.secretName" -}}
{{- .Values.paperless.existingSecret | default (include "paperless-ngx.fullname" .) }}
{{- end }}

{{/*
Key inside that Secret for one logical value. The chart's own Secret always uses the
default names; paperless.existingSecretKeys only overrides them for an external Secret.

  {{ include "paperless-ngx.secretKey" (dict "root" . "key" "adminPassword") }}
*/}}
{{- define "paperless-ngx.secretKey" -}}
{{- $defaults := dict
  "adminPassword" "admin-password"
  "secretKey" "secret-key"
  "dbPassword" "db-password"
  "redisPassword" "redis-password"
  "socialaccountProviders" "socialaccount-providers" -}}
{{- $default := get $defaults .key -}}
{{- if .root.Values.paperless.existingSecret -}}
{{- get (.root.Values.paperless.existingSecretKeys | default dict) .key | default $default -}}
{{- else -}}
{{- $default -}}
{{- end -}}
{{- end }}

{{/*
The `data` block of the Secret this chart renders. A partial on purpose: the pods checksum it to
roll when a credential changes, and a template in templates/ cannot be included from another one
under helm-unittest's per-template rendering. Only ever rendered into the Secret itself or piped
into sha256sum - never into a pod spec.
*/}}
{{- define "paperless-ngx.secretData" -}}
admin-password: {{ .Values.paperless.env.PAPERLESS_ADMIN_PASSWORD | b64enc | quote }}
secret-key: {{ .Values.paperless.env.PAPERLESS_SECRET_KEY | b64enc | quote }}
{{- if not .Values.paperless.database.enabled }}
db-password: {{ .Values.paperless.database.password | b64enc | quote }}
{{- end }}
{{- if .Values.paperless.redis.auth.enabled }}
redis-password: {{ .Values.paperless.redis.password | b64enc | quote }}
{{- end }}
{{- if .Values.paperless.authentik.enabled }}
authentik-client-secret: {{ .Values.paperless.authentik.clientSecret | b64enc | quote }}
socialaccount-providers: {{ include "paperless-ngx.socialaccountProviders" . | b64enc | quote }}
{{- end }}
{{- end }}

{{/*
The PAPERLESS_SOCIALACCOUNT_PROVIDERS document. It carries the OIDC client secret, so it
only ever goes into a Secret - never into an env value in the pod spec.
*/}}
{{- define "paperless-ngx.socialaccountProviders" -}}
{{- $serverUrl := .Values.paperless.authentik.oidcWellKnownUrl | default (printf "https://%s/application/o/%s/.well-known/openid-configuration"
  .Values.paperless.authentik.domain
  .Values.paperless.authentik.applicationSlug) -}}
{{- printf `{"openid_connect": {"OAUTH_PKCE_ENABLED": true, "APPS": [{"provider_id": "authentik", "name": "authentik", "client_id": "%s", "secret": "%s", "settings": {"server_url": "%s", "fetch_userinfo": true}}], "SCOPE": ["openid", "profile", "email"]}}` .Values.paperless.authentik.clientId .Values.paperless.authentik.clientSecret $serverUrl -}}
{{- end }}


{{/*
A parser subchart's app.kubernetes.io/name and Service name, mirroring the
subchart's own name/fullname helpers. The subchart's values are not merged
into this scope, so only what the user set under tika: / gotenberg: is seen.

  {{ include "paperless-ngx.parserName" (dict "root" . "chart" "tika") }}
*/}}
{{- define "paperless-ngx.parserName" -}}
{{- $values := get .root.Values .chart | default dict -}}
{{- default .chart $values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{- define "paperless-ngx.parserFullname" -}}
{{- $values := get .root.Values .chart | default dict -}}
{{- if $values.fullnameOverride -}}
{{- $values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .chart $values.nameOverride -}}
{{- if contains $name .root.Release.Name -}}
{{- .root.Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .root.Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Every image tag is required: the deployment pins them, the chart ships none. The subcharts
default to their own appVersion, so their tags are checked here.
*/}}
{{- define "paperless-ngx.validateImages" -}}
{{- $_ := required "image.tag is required: pin it as <tag>@sha256:<digest>" .Values.image.tag -}}
{{- if .Values.paperless.gotenberg.enabled -}}
{{- $_ = required "gotenberg.image.tag is required when paperless.gotenberg.enabled: pin it with gotenberg.image.digest" .Values.gotenberg.image.tag -}}
{{- end -}}
{{- if .Values.paperless.tika.enabled -}}
{{- $_ = required "tika.image.tag is required when paperless.tika.enabled: pin it as <tag>@sha256:<digest>" .Values.tika.image.tag -}}
{{- end -}}
{{- end }}
