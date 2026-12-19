{{/*
Expand the name of the chart.
*/}}
{{- define "mailflow.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
If release name contains chart name it will be used as a full name.
*/}}
{{- define "mailflow.fullname" -}}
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
{{- define "mailflow.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels
*/}}
{{- define "mailflow.labels" -}}
helm.sh/chart: {{ include "mailflow.chart" . }}
{{ include "mailflow.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "mailflow.selectorLabels" -}}
app.kubernetes.io/name: {{ include "mailflow.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Name of one component's workload and Service.

  {{ include "mailflow.componentName" (dict "root" . "component" "backend") }}
*/}}
{{- define "mailflow.componentName" -}}
{{- printf "%s-%s" (include "mailflow.fullname" .root) .component | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{/*
Selector labels for one component. The three workloads share the name and instance labels, so
the component label is what keeps their selectors apart.
*/}}
{{- define "mailflow.componentSelectorLabels" -}}
{{ include "mailflow.selectorLabels" .root }}
app.kubernetes.io/component: {{ .component }}
{{- end }}

{{/*
Common labels for one component.
*/}}
{{- define "mailflow.componentLabels" -}}
{{ include "mailflow.labels" .root }}
app.kubernetes.io/component: {{ .component }}
{{- end }}

{{/*
The backend and frontend images. image.tag has no default; one value moves both because
upstream releases them together.
*/}}
{{- define "mailflow.tag" -}}
{{- required "image.tag is required: pin it as <tag>@sha256:<digest>" .Values.image.tag -}}
{{- end }}

{{- define "mailflow.backendImage" -}}
{{- printf "%s:%s" .Values.backend.image.repository (include "mailflow.tag" .) -}}
{{- end }}

{{- define "mailflow.frontendImage" -}}
{{- printf "%s:%s" .Values.frontend.image.repository (include "mailflow.tag" .) -}}
{{- end }}

{{/*
Whether the resolved image tag is a MailFlow release before 4.4.0, the one that still keeps
sessions in Redis and still serves the app from nginx. A tag that is not a plain x.y.z (a
branch build, `latest`) says nothing either way, so it answers no and the guardrails below stay
out of the way. Empty output is false to `if`.
*/}}
{{- define "mailflow.pre44" -}}
{{- $tag := regexReplaceAll "@.*" (include "mailflow.tag" .) "" -}}
{{- if and (regexMatch "^[0-9]+\\.[0-9]+\\.[0-9]+$" $tag) (semverCompare "<4.4.0" $tag) -}}
yes
{{- end -}}
{{- end }}

{{/*
Whether a Redis is in play at all: the one this chart deploys, or an external one named in
backend.redisUrl. 4.4.0 moved sessions to Postgres and ignores REDIS_URL, so the default
renders neither the workload nor the variable. Empty output is false to `if`.
*/}}
{{- define "mailflow.redisInUse" -}}
{{- if or .Values.redis.enabled .Values.backend.redisUrl -}}
yes
{{- end -}}
{{- end }}

{{/*
Whether the Redis this chart deploys takes a requirepass. Empty output is false to `if`.
An external Redis (redis.enabled: false) carries its own credential in backend.redisUrl.
*/}}
{{- define "mailflow.redisAuth" -}}
{{- if and .Values.redis.enabled .Values.redis.auth.enabled -}}
yes
{{- end -}}
{{- end }}

{{- define "mailflow.redisSecretKey" -}}
{{- .Values.redis.auth.existingSecretKey | default "redis-password" -}}
{{- end }}

{{/*
Whether the backend gets REDIS_PASSWORD from the Secret. Independent of redis.enabled: an
external Redis needs the same escape from a literal password in the pod spec, and the chart
renders the variable ahead of REDIS_URL so $(REDIS_PASSWORD) works inside backend.redisUrl too.
Nothing renders it when no Redis is in play at all. Empty output is false to `if`.
*/}}
{{- define "mailflow.backendRedisPassword" -}}
{{- if and (include "mailflow.redisInUse" .) .Values.redis.auth.enabled .Values.redis.auth.existingSecret -}}
yes
{{- end -}}
{{- end }}

{{/*
REDIS_URL: the Redis this chart deploys, unless backend.redisUrl names another one.
$(REDIS_PASSWORD) is expanded by the kubelet from the env var declared before this one, so the
password reaches the URL without the Secret's value ever entering the pod spec.
*/}}
{{- define "mailflow.redisUrl" -}}
{{- if .Values.backend.redisUrl -}}
{{- .Values.backend.redisUrl -}}
{{- else -}}
{{- $host := include "mailflow.componentName" (dict "root" . "component" "redis") -}}
{{- if include "mailflow.backendRedisPassword" . -}}
{{- printf "redis://:$(REDIS_PASSWORD)@%s:%v" $host .Values.redis.service.port -}}
{{- else -}}
{{- printf "redis://%s:%v" $host .Values.redis.service.port -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
BACKEND_HOST: this release's backend Service, unless frontend.backendHost names another one.
*/}}
{{- define "mailflow.backendHost" -}}
{{- .Values.frontend.backendHost | default (include "mailflow.componentName" (dict "root" . "component" "backend")) -}}
{{- end }}

{{/*
Whether backend.env carries one named variable, for the notes that say what is missing without
it. Empty output is false to `if`.

  {{ include "mailflow.hasBackendEnv" (dict "root" . "name" "APP_URL") }}
*/}}
{{- define "mailflow.hasBackendEnv" -}}
{{- $name := .name -}}
{{- range .root.Values.backend.env | default list -}}
{{- if eq (.name | default "") $name -}}
yes
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Name of one entry in cronJobs. Kubernetes caps a CronJob name at 52 characters; truncating could
give two entries the same name, so a longer one fails instead.

  {{ include "mailflow.cronJobName" (dict "root" . "name" "db-index") }}
*/}}
{{- define "mailflow.cronJobName" -}}
{{- $name := printf "%s-%s" (include "mailflow.fullname" .root) .name -}}
{{- if gt (len $name) 52 -}}
{{- fail (printf "cronJobs.%s renders the name %s, longer than the 52 characters Kubernetes allows a CronJob: shorten the key" .name $name) -}}
{{- end -}}
{{- $name -}}
{{- end }}

{{/*
Every guardrail that has to hold before anything renders. A duplicate name in a raw env list
would leave the winner to the kubelet, and a plain secret value would land in the workload
spec, which ClusterRole view reads. README: "Configuration" and "Secrets".
*/}}
{{- define "mailflow.validate" -}}
{{- $managed := dict
  "backend" (list "NODE_ENV" "PORT" "REDIS_URL" "REDIS_PASSWORD" "IMAGE_CACHE_DIR")
  "frontend" (list "NGINX_TLS" "TLS_MODE" "BACKEND_HOST" "BACKEND_PORT") -}}
{{- $hint := dict
  "NODE_ENV" "the chart pins it to production"
  "PORT" "backend.service.port"
  "REDIS_URL" "backend.redisUrl"
  "REDIS_PASSWORD" "redis.auth.existingSecret, which the chart renders ahead of REDIS_URL so $(REDIS_PASSWORD) resolves inside backend.redisUrl as well - an entry here would land after it and never expand"
  "IMAGE_CACHE_DIR" "imageCache.path"
  "NGINX_TLS" "frontend.nginxTls"
  "TLS_MODE" "frontend.tlsMode"
  "BACKEND_HOST" "frontend.backendHost"
  "BACKEND_PORT" "backend.service.port" -}}
{{- $secrets := list "SESSION_SECRET" "DB_PASSWORD" "ENCRYPTION_KEY" "VAPID_PRIVATE_KEY" "MS_CLIENT_SECRET" "GOOGLE_CLIENT_SECRET" -}}
{{- range $component := list "backend" "frontend" -}}
{{- range $entry := (index $.Values $component).env | default list -}}
{{- $name := $entry.name | default "" -}}
{{- if has $name (get $managed $component) -}}
{{- fail (printf "%s.env sets %s, which this chart derives: use %s" $component $name (get $hint $name)) -}}
{{- end -}}
{{- if and (has $name $secrets) (hasKey $entry "value") -}}
{{- fail (printf "%s.env sets %s as a plain value, which lands in the workload spec: use valueFrom.secretKeyRef, pointing at a Secret Terraform owns" $component $name) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- range $job, $spec := .Values.cronJobs -}}
{{- range $entry := ($spec | default dict).env | default list -}}
{{- if and (has ($entry.name | default "") (append $secrets "PGPASSWORD")) (hasKey $entry "value") -}}
{{- fail (printf "cronJobs.%s.env sets %s as a plain value, which lands in the workload spec: use valueFrom.secretKeyRef, pointing at a Secret Terraform owns" $job $entry.name) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $frontendSec := .Values.frontend.securityContext | default dict -}}
{{- if and (include "mailflow.pre44" .) (not (include "mailflow.redisInUse" .)) -}}
{{- fail (printf "image.tag %s is a release before 4.4.0, which keeps sessions in Redis and will not start without one: set redis.enabled=true (with redis.auth.existingSecret) or backend.redisUrl. 4.4.0 and later keep sessions in Postgres and need neither" .Values.image.tag) -}}
{{- end -}}
{{- if and (include "mailflow.pre44" .) $frontendSec.readOnlyRootFilesystem -}}
{{- fail (printf "image.tag %s serves the app from nginx, whose entrypoint rewrites /etc/nginx/conf.d/default.conf at boot: set frontend.securityContext.readOnlyRootFilesystem=false, or the pod comes up with HTTPS on, no certificate and /api/ pointed at nothing" .Values.image.tag) -}}
{{- end -}}
{{- $frontendCaps := ($frontendSec.capabilities | default dict).add | default list -}}
{{- if and (include "mailflow.pre44" .) (not (and (has "SETUID" $frontendCaps) (has "SETGID" $frontendCaps))) -}}
{{- fail (printf "image.tag %s serves the app from nginx, whose master runs as root and starts each worker with setgid()/setuid(): add SETUID and SETGID to frontend.securityContext.capabilities.add, or drop: [ALL] makes every worker exit at init, the master respawns them forever and nothing is served" .Values.image.tag) -}}
{{- end -}}
{{- if ne (.Values.frontend.tlsMode | toString) "off" -}}
{{- if has (.Values.frontend.tlsMode | toString) (list "self-signed" "letsencrypt") -}}
{{- fail (printf "frontend.tlsMode=%s serves HTTPS on port 443, which this chart does not publish: it gives the frontend port 80 only, for an ingress that terminates TLS. letsencrypt serves nothing else at all - its only Caddy site matches the DOMAIN host, so the kubelet's GET / on the pod IP answers 404 and liveness restarts the pod. Terminate TLS at the ingress and leave this off" (.Values.frontend.tlsMode | toString)) -}}
{{- end -}}
{{- fail (printf "frontend.tlsMode is %q: this chart serves plain HTTP on port 80 behind a TLS-terminating ingress, so off is the only mode it can render - and it is never empty, because the Caddy frontend reads an unset TLS_MODE as self-signed" (.Values.frontend.tlsMode | toString)) -}}
{{- end -}}
{{- if and (contains "$(REDIS_PASSWORD)" (.Values.backend.redisUrl | toString)) (not (include "mailflow.backendRedisPassword" .)) -}}
{{- fail "backend.redisUrl references $(REDIS_PASSWORD) but nothing defines it: set redis.auth.existingSecret (and keep redis.auth.enabled), or the literal string reaches Redis as the password" -}}
{{- end -}}
{{- if and (include "mailflow.redisAuth" .) (not .Values.redis.auth.existingSecret) -}}
{{- fail "redis.auth.existingSecret is required: Redis holds MailFlow's sessions, a session is mailbox access, and nothing in front of port 6379 asks for a credential. Point it at a Secret carrying the password, or set redis.auth.enabled=false to accept an open Redis" -}}
{{- end -}}
{{- if not .Values.imageCache.path -}}
{{- fail "imageCache.path is required: it is both IMAGE_CACHE_DIR and the emptyDir mount path" -}}
{{- end -}}
{{- end }}
