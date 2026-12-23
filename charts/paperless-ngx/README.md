# paperless-ngx

![Version: 3.1.0](https://img.shields.io/badge/Version-3.1.0-informational?style=flat-square) ![Type: application](https://img.shields.io/badge/Type-application-informational?style=flat-square) ![AppVersion: 3.5.1](https://img.shields.io/badge/AppVersion-3.5.1-informational?style=flat-square)

A Helm chart for Paperless-ngx - A community-supported open-source document management system

## Secrets

There are two paths, and they are mutually exclusive.

**Inline (the default).** Leave `paperless.existingSecret` empty and the chart renders a Secret
named after the release, from the values you pass it:

| Key | From |
|---|---|
| `admin-password` | `paperless.env.PAPERLESS_ADMIN_PASSWORD` |
| `secret-key` | `paperless.env.PAPERLESS_SECRET_KEY` |
| `db-password` | `paperless.database.password`, only when `paperless.database.enabled` is false |
| `redis-password` | `paperless.redis.password`, only when `paperless.redis.auth.enabled` is true |
| `authentik-client-secret` | `paperless.authentik.clientSecret`, only when `paperless.authentik.enabled` is true |
| `socialaccount-providers` | the `PAPERLESS_SOCIALACCOUNT_PROVIDERS` document the chart composes, only when `paperless.authentik.enabled` is true |

**External.** Set `paperless.existingSecret` to the name of a Secret in the release namespace
that you manage yourself — a 1Password Connect operator item, an ExternalSecret, anything. The
chart then renders no Secret at all and reads every sensitive env var from yours. The key names
default to the ones in the table above and are overridable per value under
`paperless.existingSecretKeys`, so an operator-delivered Secret can keep its own field names:

```yaml
paperless:
  existingSecret: paperless-ngx-credentials
  existingSecretKeys:
    adminPassword: admin-password
    secretKey: secret-key
    dbPassword: db-password
    redisPassword: redis-password
    socialaccountProviders: socialaccount-providers
```

The external Secret has to carry every key the release actually uses: `adminPassword` and
`secretKey` always, `dbPassword` unless `paperless.database.enabled` is true (that path takes
the password from the PostgreSQL subchart's own Secret), `redisPassword` when
`paperless.redis.auth.enabled` is true, and `socialaccountProviders` when
`paperless.authentik.enabled` is true.

Usernames stay in values either way: `PAPERLESS_ADMIN_USER` and `PAPERLESS_DBUSER` are plain env
values, as are the host, port and database name.

## The OIDC provider document

Paperless takes its whole social-account configuration as one JSON env var,
`PAPERLESS_SOCIALACCOUNT_PROVIDERS`, and that document contains the OIDC client secret. An env
`value` would put it in the pod spec in cleartext, readable by anyone with `get pod`, so the
chart never renders it as one: the document goes into a Secret and the env var is a
`secretKeyRef`.

On the inline path the chart composes the document from `paperless.authentik.clientId`,
`clientSecret` and either `oidcWellKnownUrl` or `domain` + `applicationSlug`, and writes it to
its own Secret under `socialaccount-providers`. Nothing changes for you.

On the external path *you* supply the finished document under the `socialaccountProviders` key,
`server_url` included, and the chart ignores `paperless.authentik.clientId`, `clientSecret`,
`domain`, `applicationSlug` and `oidcWellKnownUrl`. The shape the chart itself produces, for
reference:

```json
{"openid_connect": {"OAUTH_PKCE_ENABLED": true, "APPS": [{"provider_id": "authentik", "name": "authentik", "client_id": "…", "secret": "…", "settings": {"server_url": "https://auth.example.com/application/o/paperless/.well-known/openid-configuration", "fetch_userinfo": true}}], "SCOPE": ["openid", "profile", "email"]}}
```

The remaining Authentik values — `logoutUrl`, `autoSignup`, `allowSignups` — are plain env vars
on both paths.

## The Redis broker

The chart always deploys the Redis broker Paperless needs and points `PAPERLESS_REDIS` at the
Service it creates. That broker holds every Celery task and the whole cache, and a Service is
reachable from any pod in the namespace, so `paperless.redis.auth.enabled` (default `true`)
starts it with `--requirepass` and authenticates Paperless against it. Without auth, anything
that can open a connection reads, rewrites and deletes the queue and the cache.

The password is never a value in the pod spec. The broker starts through `sh -c`, which checks
`$REDIS_PASSWORD` is non-empty and then `exec`s `redis-server … --requirepass "$REDIS_PASSWORD"`;
Paperless takes it as `redis://:$(PAPERLESS_REDIS_PASSWORD)@<release>-redis:6379`. Both variables
come from the same Secret key through `secretKeyRef` (`redis-password`, see **Secrets** above) —
Kubernetes expands `$(…)` in the app's env value, the shell expands `$REDIS_PASSWORD` in the
broker. The guard is there because `required` only covers the Secret this chart renders: an
external Secret whose `redis-password` key is empty would otherwise start the broker with
`--requirepass ""`, which is no password at all, and Paperless would connect over `redis://:@…`
without an error anywhere. Two consequences:

- **The password must be URL-safe — alphanumeric is the safe choice.** It sits inside a URL, so
  `@`, `:`, `/`, `#`, `?` and `%` change where Paperless connects or what it sends.
- **A probe or shell command that needs `redis-cli` passes the password in `REDISCLI_AUTH`, not
  in `-a`.** A command-line flag is visible in the container's process list; this chart ships no
  Redis probe today.

`paperless.redis.password` has no default, so a render with auth on and no password fails
rather than starting a broker that looks authenticated and is not (an empty `--requirepass`
disables auth in Redis). With `paperless.existingSecret` set, the value comes from that Secret
instead and `paperless.redis.password` is unused. Setting `paperless.redis.auth.enabled: false`
restores the 2.x behaviour: no `--requirepass`, no credential in the URL.

### Rotating the password

Both pods read the password once, at pod start, through `secretKeyRef`. Changing the key alone
changes nothing in either pod spec, so neither rolls, and a release where only one of them
restarts leaves the app with a password the broker does not accept (`WRONGPASS`) until the other
one does too.

On the inline path the chart handles it: both pod templates carry a `checksum/secret` annotation
over the Secret's contents, so a new `paperless.redis.password` rolls the app pod and the broker
in the same release. The annotation is a SHA-256 digest of the rendered Secret data and never
the values themselves.

On the external path the chart renders no Secret, cannot see the key, and adds no checksum. Roll
both pods yourself in the release that rotates the key: an annotation under
`paperless.redis.podAnnotations` for the broker and one under `podAnnotations` for the app pod —
any value that changes, for instance `rollout/credentials: <the rotation's date or id>`.

`networkPolicy.redis.enabled` (default `true`) renders a NetworkPolicy that admits only the
Paperless app pod to the broker on `6379`. The app pod is identified by having no
`app.kubernetes.io/component` label — the same selector reasoning the parsers policy uses — so
the short-lived `helm test` pod matches it too; that pod connects to the Paperless Service and
never to Redis. A `podLabels` entry that sets `app.kubernetes.io/component` therefore locks the
app pod out of the broker. The policy needs a CNI that enforces NetworkPolicy; it is defence in
depth behind the password, not a replacement for it.

## Tika and Gotenberg

Both default to `enabled: true` and deploy as subcharts. Neither authenticates callers, so
`networkPolicy.parsers.enabled` (default `true`) renders a NetworkPolicy that admits only the
Paperless pod to them. Set it to `false` if another workload needs the parsers.

`networkPolicy.parsersEgress.enabled` (default `true`) renders the other half: a NetworkPolicy
with `policyTypes: [Egress]` and no rules, which denies both parser pods every outbound
destination, DNS included. Neither needs one — Paperless opens the connection and the reply
rides that same conntracked flow — and both parse files whoever uploads them chose. This is
what covers the outbound paths Gotenberg's own filters do not see (below), its `downloadFrom`
field and its webhook URLs. If a deployment really does need name resolution in a parser pod,
replace the policy with one that allows kube-dns only, and say why. Needs a CNI that enforces
NetworkPolicy.

### Gotenberg egress

The NetworkPolicy above only restricts traffic *to* the parsers. Gotenberg itself converts
uploaded documents, and those documents choose the URLs it fetches: `.eml` HTML in Chromium,
and external content linked from an OOXML, RTF or ODF file in LibreOffice (OOXML
`TargetMode="External"`, RTF `INCLUDEPICTURE`, Calc external data). LibreOffice resolves those
in its own libcurl, which is why Gotenberg 8.32.0 put a forward proxy in front of it
([CVE-2026-42591](https://nvd.nist.gov/vuln/detail/CVE-2026-42591)) and added four flags that
default permissive.

This chart denies both IP classes — `gotenberg.libreOffice.denyPrivateIps` and
`denyPublicIps`, with no allow-list — so the proxy answers `403` to every destination it sees:
no cluster-internal fetch and no tracking pixel from a document's linked content. Converting a
document needs no network. A document that links remote content renders with that content
missing, which is the same result LibreOffice's own `BlockUntrustedRefererLinks` produces for
an uploaded file. Set either value to `false` to let those fetches through, or set
`gotenberg.libreOffice.allowList` to a terminated pattern (`^https?://internal\.svc(:|/|$)`) —
a URL it matches skips both checks.

These flags only cover what the proxy sees, which is LibreOffice's own UCB and libcurl
fetches. Two outbound paths on 8.x go around them and no 8.x release fixes either:

- [GHSA-3v3v-7mvv-p8cw](https://github.com/gotenberg/gotenberg/security/advisories/GHSA-3v3v-7mvv-p8cw)
  (critical, CVSS 9.0, v8 through 8.40.0, fixed in 9.11.1). A signed document makes NSS fetch
  the signer certificate's `caIssuers` URL. That request ignores the proxy configuration and
  `http_proxy`, so no `--libreoffice-*` filter applies to it, and NSS does not strip CR/LF from
  the URL, which allows header injection against an unauthenticated internal service.
- [GHSA-f6qc-32f9-m9cq](https://github.com/gotenberg/gotenberg/security/advisories/GHSA-f6qc-32f9-m9cq)
  (moderate, CVSS 5.8, v8 through 8.40.0, fixed in 9.13.0). A second SSRF path out of an
  untrusted `.docx`, reproduced upstream on 9.11.1 — that is, with the filters present.

Both stay open until the chart can move to Gotenberg 9; see below for why it cannot yet. Treat
the two flags as narrowing the LibreOffice fetch surface, not as closing Gotenberg's egress —
they run inside the pod, and what closes the pod's egress is the deny-all policy above.

### Why Gotenberg stays on 8.x

`gotenberg.image.tag` is pinned to the last 8.x release. Gotenberg 9 moves
`/forms/pdfengines/*` to `/forms/pdf/*` (404) and renames the LibreOffice `pdfa` form field to
`nativePdfa` (400). Paperless talks to Gotenberg through
[`gotenberg-client`](https://github.com/stumpylog/gotenberg-client), pinned `~=1.0`, which only
speaks the 8.x API, so Gotenberg 9 breaks `.eml` merging and Office conversion.

The 8.x image still carries Chromium criticals that are fixed only in Gotenberg 9.10.0+, plus
the two LibreOffice SSRF advisories above. Until the chart can move,
`gotenberg.chromium.disableJavaScript` and `gotenberg.chromium.allowList` keep Chromium from
running script or fetching anything except the uploaded file, the two `libreOffice` deny flags
narrow the LibreOffice fetch surface, and `networkPolicy.parsersEgress` denies the pod every
destination on a CNI that enforces it. Those are mitigations, not fixes.

Upstream state, checked 2026-12-02: no Gotenberg 9 work is in progress.

- paperless-ngx [#14839](https://github.com/paperless-ngx/paperless-ngx/issues/14839) ("Gotenberg
  9 breaks Paperless-ngx") was closed as not planned; a maintainer said v9 is not supported yet
  and support would appear in the release notes. No feature request is open.
- paperless-ngx [#14926](https://github.com/paperless-ngx/paperless-ngx/pull/14926), Dependabot's
  bump to Gotenberg 9.9, failed the mail-merge tests and was closed and ignored.
- gotenberg-client [#149](https://github.com/stumpylog/gotenberg-client/issues/149) (the v9 404s
  and 400s) was closed as a feature request. Its 1.2.0 release has no v9 support, and its
  Gotenberg `:edge` CI job is allowed to fail.

Gotenberg 9 becomes possible in two steps: gotenberg-client ships a release that speaks the 9.x
API, then paperless-ngx raises its `gotenberg-client` pin. The
[`upstream-gotenberg-watch`](https://github.com/NigelVanHattum/Homelab-Helm-charts/blob/master/.github/workflows/upstream-gotenberg-watch.yaml) workflow
checks both weekly and opens an issue in this repository when either moves. Only then is it
worth re-testing paperless-ngx against Gotenberg 9 and dropping the 8.x pin.

## Requirements

| Repository | Name | Version |
|------------|------|---------|
| https://apache.jfrog.io/artifactory/tika | tika | 3.2.2 |
| https://maikumori.github.io/helm-charts | gotenberg | 1.31.0 |

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| affinity | object | `{}` |  |
| fullnameOverride | string | `""` |  |
| gotenberg.chromium.allowList | string | `"^file:///tmp/.*"` | Chromium outbound allow-list. Gotenberg writes each request's uploaded files under `/tmp/<uuid>/`, and a non-matching URL is refused, so Chromium loads the uploaded `.eml` page and nothing else: no tracking pixels, no remote script or media, no cluster-internal fetch. Same value as upstream's `docker-compose.*-tika.yml`. |
| gotenberg.chromium.disableJavaScript | bool | `true` | Disable JavaScript in Chromium. Paperless renders attacker-authored `.eml` HTML here, and the pinned 8.x image carries unpatched Chromium criticals (fixed only in Gotenberg 9), so scripting stays off. Paperless' own mail template is static HTML; upstream's `docker-compose.*-tika.yml` sets the same flag. |
| gotenberg.image.digest | string | `""` | Multi-arch index digest for `gotenberg.image.tag`. Update both together. |
| gotenberg.image.tag | string | `""` | Required when `paperless.gotenberg.enabled`, no default: the subchart's appVersion is not used. Stay on 8.x: Gotenberg 9 (subchart 2.x) moves `/forms/pdfengines/*` to `/forms/pdf/*` (404) and renames the LibreOffice `pdfa` form field to `nativePdfa` (400). paperless-ngx 3.5.1 pins `gotenberg-client~=1.0`, which sends the Gotenberg 8 route and field, so Gotenberg 9 breaks `.eml` merge and Office conversion. |
| gotenberg.libreOffice.denyPrivateIps | bool | `true` | Reject LibreOffice outbound fetches resolving to a non-public IP. Paperless converts attacker-authored Office documents here, and an OOXML/RTF/ODF file can link external content that LibreOffice fetches itself (OOXML `TargetMode="External"`, RTF `INCLUDEPICTURE`, Calc external data), so those fetches must not reach cluster addresses. |
| gotenberg.libreOffice.denyPublicIps | bool | `true` | Reject LibreOffice outbound fetches resolving to a public IP. Converting a document needs no network, and a fetch that does leave confirms processing to whoever authored the document, so egress stays off entirely, as it is for Chromium above. |
| httpRoute | object | `{"annotations":{},"enabled":false,"hostnames":["chart-example.local"],"parentRefs":[{"name":"gateway","sectionName":"http"}],"rules":[{"matches":[{"path":{"type":"PathPrefix","value":"/headers"}}]}]}` | Expose the service via gateway-api HTTPRoute Requires Gateway API resources and suitable controller installed within the cluster (see: https://gateway-api.sigs.k8s.io/guides/) |
| image.pullPolicy | string | `"IfNotPresent"` |  |
| image.repository | string | `"ghcr.io/paperless-ngx/paperless-ngx"` |  |
| image.tag | string | `""` | Required, no default: the deployment pins it, as `<tag>@sha256:<digest>`. An empty value fails the render. |
| imagePullSecrets | list | `[]` |  |
| ingress.annotations | object | `{}` |  |
| ingress.className | string | `""` |  |
| ingress.enabled | bool | `false` |  |
| ingress.hosts[0].host | string | `"chart-example.local"` |  |
| ingress.hosts[0].paths[0].path | string | `"/"` |  |
| ingress.hosts[0].paths[0].pathType | string | `"ImplementationSpecific"` |  |
| ingress.tls | list | `[]` |  |
| livenessProbe.httpGet.path | string | `"/"` |  |
| livenessProbe.httpGet.port | string | `"http"` |  |
| nameOverride | string | `""` |  |
| networkPolicy.parsers.enabled | bool | `true` | Restrict ingress to the Tika and Gotenberg pods to the Paperless pod. Needs a CNI that enforces NetworkPolicy; Flannel creates the object and ignores it. |
| networkPolicy.parsersEgress.enabled | bool | `true` | Deny all egress from the Tika and Gotenberg pods. Converting a document needs no outbound traffic from either, and both parse attacker-authored files, so neither gets a destination — DNS included. This also covers the outbound paths Gotenberg's own `--libreoffice-*` filters do not see. Needs a CNI that enforces NetworkPolicy. |
| networkPolicy.redis.enabled | bool | `true` | Restrict ingress to the Redis broker to the Paperless app pod, on 6379. The app pod is selected by the absence of an `app.kubernetes.io/component` label, so a `podLabels` entry that sets that key locks the app out of the broker. Needs a CNI that enforces NetworkPolicy. |
| nodeSelector | object | `{}` |  |
| paperless.authentik.allowSignups | bool | `true` |  |
| paperless.authentik.applicationSlug | string | `""` |  |
| paperless.authentik.autoSignup | bool | `true` |  |
| paperless.authentik.clientId | string | `""` |  |
| paperless.authentik.clientSecret | string | `""` |  |
| paperless.authentik.domain | string | `""` |  |
| paperless.authentik.enabled | bool | `false` |  |
| paperless.authentik.logoutUrl | string | `""` |  |
| paperless.authentik.oidcWellKnownUrl | string | `""` |  |
| paperless.database.enabled | bool | `false` |  |
| paperless.database.host | string | `""` |  |
| paperless.database.name | string | `"paperless"` |  |
| paperless.database.password | string | `""` |  |
| paperless.database.port | int | `5432` |  |
| paperless.database.user | string | `"paperless"` |  |
| paperless.env.PAPERLESS_ADMIN_PASSWORD | string | `""` |  |
| paperless.env.PAPERLESS_ADMIN_USER | string | `"admin"` |  |
| paperless.env.PAPERLESS_OCR_LANGUAGE | string | `"eng"` |  |
| paperless.env.PAPERLESS_SECRET_KEY | string | `""` |  |
| paperless.env.PAPERLESS_TIME_ZONE | string | `"UTC"` |  |
| paperless.env.PAPERLESS_URL | string | `""` |  |
| paperless.existingSecret | string | `""` | Name of a Secret this chart does not own, holding every sensitive value. When set, the chart renders no Secret of its own and reads the admin password, `PAPERLESS_SECRET_KEY`, the database password and the whole `PAPERLESS_SOCIALACCOUNT_PROVIDERS` document from it through `secretKeyRef`. Leave empty for the default inline path, where the chart writes a Secret from the values below. See the "Secrets" section above. |
| paperless.existingSecretKeys | object | `{"adminPassword":"admin-password","dbPassword":"db-password","redisPassword":"redis-password","secretKey":"secret-key","socialaccountProviders":"socialaccount-providers"}` | Keys to read from `paperless.existingSecret`. Only used when that is set; the Secret the chart renders itself always uses these same names. |
| paperless.existingSecretKeys.adminPassword | string | `"admin-password"` | Key holding `PAPERLESS_ADMIN_PASSWORD`. |
| paperless.existingSecretKeys.dbPassword | string | `"db-password"` | Key holding `PAPERLESS_DBPASS`. Not read when `paperless.database.enabled` is true — that path takes the password from the PostgreSQL subchart's own Secret. |
| paperless.existingSecretKeys.redisPassword | string | `"redis-password"` | Key holding the Redis broker's password, read by both the broker and Paperless. Only read when `paperless.redis.auth.enabled` is true. The value must be URL-safe (alphanumeric): it is interpolated into the `PAPERLESS_REDIS` URL. |
| paperless.existingSecretKeys.secretKey | string | `"secret-key"` | Key holding `PAPERLESS_SECRET_KEY`. |
| paperless.existingSecretKeys.socialaccountProviders | string | `"socialaccount-providers"` | Key holding the complete `PAPERLESS_SOCIALACCOUNT_PROVIDERS` JSON document, client id, client secret and `server_url` included. Only read when `paperless.authentik.enabled` is true, and then `paperless.authentik.clientId`, `clientSecret`, `domain`, `applicationSlug` and `oidcWellKnownUrl` are all unused. |
| paperless.extraEnv | list | `[]` |  |
| paperless.gotenberg.enabled | bool | `true` |  |
| paperless.gotenberg.url | string | `""` |  |
| paperless.persistence.consume.enabled | bool | `true` |  |
| paperless.persistence.consume.existingVolume | string | `""` |  |
| paperless.persistence.consume.matchExpressions | object | `{}` |  |
| paperless.persistence.consume.matchLabels | object | `{}` |  |
| paperless.persistence.consume.size | string | `"10Gi"` |  |
| paperless.persistence.consume.storageClass | string | `""` |  |
| paperless.persistence.consume.useExistingPvc | string | `""` |  |
| paperless.persistence.data.enabled | bool | `true` |  |
| paperless.persistence.data.existingVolume | string | `""` |  |
| paperless.persistence.data.matchExpressions | object | `{}` |  |
| paperless.persistence.data.matchLabels | object | `{}` |  |
| paperless.persistence.data.size | string | `"10Gi"` |  |
| paperless.persistence.data.storageClass | string | `""` |  |
| paperless.persistence.data.useExistingPvc | string | `""` |  |
| paperless.persistence.media.enabled | bool | `true` |  |
| paperless.persistence.media.existingVolume | string | `""` |  |
| paperless.persistence.media.matchExpressions | object | `{}` |  |
| paperless.persistence.media.matchLabels | object | `{}` |  |
| paperless.persistence.media.size | string | `"50Gi"` |  |
| paperless.persistence.media.storageClass | string | `""` |  |
| paperless.persistence.media.useExistingPvc | string | `""` |  |
| paperless.redis.auth.enabled | bool | `true` | Start the broker with `--requirepass` and authenticate Paperless against it. A broker any pod in the namespace can reach should require auth: without it, anything that can open a connection reads, rewrites and deletes every queued task and the whole cache. |
| paperless.redis.image.digest | string | `""` | Digest `paperless.redis.image.tag` resolved to. Rendered as `<tag>@<digest>`; change both together. |
| paperless.redis.image.pullPolicy | string | `"IfNotPresent"` | Pull policy for the Redis image. |
| paperless.redis.image.repository | string | `"redis"` | Redis image repository for the broker this chart deploys. |
| paperless.redis.image.tag | string | `""` | Required, no default: a patch release, never a moving `7-alpine`. |
| paperless.redis.password | string | `""` | Password for the broker, written to the chart's Secret and read back by both pods through `secretKeyRef`. Required when `paperless.redis.auth.enabled` is true and `paperless.existingSecret` is empty; with an external Secret the value lives there under `paperless.existingSecretKeys.redisPassword` instead. Must be URL-safe (alphanumeric): it is interpolated into the `PAPERLESS_REDIS` URL. |
| paperless.redis.podAnnotations | object | `{}` | Annotations on the Redis pod template. The broker reads the password once, at pod start, so rotating it in an external Secret only reaches the broker when the pod rolls: change an annotation here in the same release that changes the password. With the chart's own Secret a `checksum/secret` annotation is added here and on the app pod, and rolls both for you. |
| paperless.tika.enabled | bool | `true` |  |
| paperless.tika.url | string | `""` |  |
| podAnnotations | object | `{}` |  |
| podLabels | object | `{}` |  |
| podSecurityContext | object | `{}` |  |
| readinessProbe.httpGet.path | string | `"/"` |  |
| readinessProbe.httpGet.port | string | `"http"` |  |
| replicaCount | int | `1` |  |
| resources | object | `{}` |  |
| securityContext | object | `{}` |  |
| service.port | int | `8000` |  |
| service.type | string | `"ClusterIP"` |  |
| tika.image.tag | string | `""` | Required when `paperless.tika.enabled`, no default: the subchart's own appVersion `3.2.2.0-full` is not used. The subchart has no `image.digest` key, so the digest rides in this one string and renders as `<tag>@<digest>`; change both together. Stays on the 3.x line: Tika 4 dropped `/tika/form/*` and renamed the `X-TIKA:*` metadata keys, and paperless-ngx pins `tika-client~=1.0`, which speaks only Tika 3. |
| tolerations | list | `[]` |  |
| volumeMounts | list | `[]` |  |
| volumes | list | `[]` |  |

