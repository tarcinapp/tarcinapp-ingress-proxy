# tarcinapp-ingress-proxy (TIP)

**Layer I — Client & Entrance Layer**

TIP is the edge proxy for the tarcinapp suite. It sits in front of all
internal services and provides:

- **Route-based traffic splitting:**
  - `{TIP_API_PREFIX}` → entity-persistence-gateway (EPG) — prefix stripped before forwarding
  - `/search/` → entity-search-gateway (ESG, planned)
  - `/` → static UI assets (example `index.html`)
- **TLS termination** — add your cert to `conf/conf.d/` as a second vhost
- **Single entry point for browsers** — eliminates browser-side CORS entirely
- **Static file serving** for example UIs (nginx:alpine, no Node.js required)

**Architecture position:**

```
Browser → TIP (this) → EPG → EPBO → EPC → EPS → MongoDB
```

## Repository structure

```
tarcinapp-ingress-proxy/
├── Dockerfile                     — nginx:1.27-alpine + envsubst entrypoint
├── entrypoint.sh                  — envsubst *.conf.tmpl → *.conf at startup
├── conf/
│   ├── nginx.conf                 — http block, proxy defaults, include conf.d/
│   └── conf.d/
│       └── default.conf.tmpl      — routing template (envsubst variables)
├── env.d/
│   └── tip.env                    — Compose interpolation defaults (tracked)
└── .context/
    └── 15_COMPONENT_tip.md        — AI-agent context document (planned)
```

## Configuration

All routing targets are injected via environment variables at container startup.
The [`entrypoint.sh`](entrypoint.sh) script runs `envsubst` over every
`conf/conf.d/*.conf.tmpl` file and writes the rendered result to
`/etc/nginx/conf.d/` before nginx starts.

| Variable | Default | Description |
|---|---|---|
| `TIP_API_PREFIX` | `/api/` | URL prefix TIP matches and **strips** before forwarding to EPG. Must start and end with `/`. |
| `TIP_EPG_HOST` | `epg` | EPG container DNS name |
| `TIP_EPG_PORT` | `8081` | EPG internal port |
| `TIP_STATIC_ROOT` | `/usr/share/nginx/html` | Filesystem root for static assets |
| `TIP_HOST_PORT` | `80` | Host port (Compose interpolation only, not passed to container) |

Defaults are set in [`env.d/tip.env`](env.d/tip.env) and exported by
[`entrypoint.sh`](entrypoint.sh) so they apply even when the variable is
absent from the environment.

## How prefix stripping works

`TIP_API_PREFIX` drives both the nginx `location` block and the `proxy_pass`
target. nginx's `proxy_pass` with a trailing URI automatically strips the
matched location prefix:

```
TIP_API_PREFIX=/api/

  Client:  GET /api/books
  TIP:     location /api/  →  proxy_pass http://epg:8081/
           → EPG receives: GET /books

  Client:  GET /api/v1/entities/abc
  TIP:     → EPG receives: GET /v1/entities/abc
```

**`TIP_API_PREFIX` and EPG's `app.inbound.baseUri` are completely independent.**
TIP strips its prefix before the request reaches EPG. EPG never sees the prefix.
Configure each side separately to match your deployment topology:

| `TIP_API_PREFIX` | EPG `app.inbound.baseUri` | Client calls | EPG sees |
|---|---|---|---|
| `/api/` | `/` | `/api/books` | `/books` |
| `/` | `/` | `/books` | `/books` |
| `/app/` | `/api/v1/` | `/app/api/v1/books` | `/api/v1/books` |
| `/` | `/api/v1/` | `/api/v1/books` | `/api/v1/books` |

## Routing table

**Single-app mode** (`TIP_APPS` unset):

| Inbound path | Upstream | Behaviour |
|---|---|---|
| `{TIP_API_PREFIX}...` | `http://{TIP_EPG_HOST}:{TIP_EPG_PORT}/...` | Prefix stripped; remainder forwarded |
| `/` (catch-all) | `${TIP_STATIC_ROOT}` on disk | Serves `index.html` if mounted, otherwise 404 |

**Multi-app mode** (`TIP_APPS=/books/:books-epg:8081,/inventory/:inventory-epg:8081`):

| Inbound path | Upstream | Behaviour |
|---|---|---|
| `/books/...` | `http://books-epg:8081/...` | Prefix `/books/` stripped |
| `/inventory/...` | `http://inventory-epg:8081/...` | Prefix `/inventory/` stripped |
| `/` (catch-all) | `${TIP_STATIC_ROOT}` on disk | Serves `index.html` if mounted, otherwise 404 |

Each location block enforces method restriction (405) and Content-Type guard (415) in both modes.

## OAS server URL — operator obligation

> **This is a deployment-time configuration responsibility. TIP cannot automate it.**

EPG embeds `app.oas.servers[0].url` verbatim into every generated OpenAPI spec.
Any client that reads the spec — SDK generators, Swagger UI, Postman, `curl
--location` — will use that URL as the base for every API call. If TIP sits in
front of EPG and that field still points to EPG's internal host:port, the spec
documents an address that clients cannot or should not reach directly.

**Rule:** set `app.oas.servers[0].url` in the deployment's `app-oas.yml` to
**TIP's public host + `TIP_API_PREFIX` (without the trailing slash)**.

| Deployment topology | Correct `servers[0].url` |
|---|---|
| TIP on `localhost:80`, `TIP_API_PREFIX=/` | `http://localhost` |
| TIP on `localhost:80`, `TIP_API_PREFIX=/api/` | `http://localhost/api` |
| TIP on `localhost:80`, `TIP_API_PREFIX=/books-app/` | `http://localhost/books-app` |
| No TIP, EPG accessed directly on port 8082 | `http://localhost:8082` |
| Production, TLS load balancer | `https://api.myapp.com` |

This value is set in each example's `configs/core/epg/app-oas.yml` override,
which is bind-mounted into EPG at `/opt/config/`. The EPG classpath default
(`app-oas.yml`) documents the same rule with examples and is the authoritative
reference for operators writing a new deployment config.

## Build

```sh
docker build -t tarcinapp/tarcinapp-ingress-proxy:latest .
```

## Run standalone (no Compose)

```sh
docker run --rm \
  -p 80:80 \
  -e TIP_API_PREFIX=/ \
  -e TIP_EPG_HOST=localhost \
  -e TIP_EPG_PORT=8081 \
  -v $(pwd)/examples/books/ui/index.html:/usr/share/nginx/html/index.html:ro \
  tarcinapp/tarcinapp-ingress-proxy:latest
```

## Use with tarcinapp-suite Compose

TIP is included as a core service in `tarcinapp-suite/deploy/compose/core/tip.yml`.
Pass its env-file on the CLI alongside the other service env-files:

```sh
docker compose \
  -f examples/books/docker-compose.yml \
  --env-file deploy/compose/env.d/core/tip.env \
  ... \
  --profile full \
  up -d
```

The books example bind-mounts `examples/books/ui/index.html` over
`/usr/share/nginx/html/index.html` and sets `TIP_API_PREFIX=/`, so the UI
fetches `/books` and TIP forwards it directly to EPG.

## TLS

Add a second vhost file to `conf/conf.d/` for port 443. Mount your cert and
key as volumes. The base container does not include any certs.

## Extending

To override routing for a specific example, bind-mount an additional
`*.conf.tmpl` file into `/etc/nginx/conf.d.tmpl/` in the example's
`docker-compose.yml`. The entrypoint processes every `*.conf.tmpl` file it
finds there, so example-specific routes layer cleanly on top of the defaults.
