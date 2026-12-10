#!/bin/sh
# =============================================================================
# tarcinapp-ingress-proxy — entrypoint fragment
#
# Runs as part of the nginx:alpine base image's /docker-entrypoint.d/ chain
# (filename 40-tip-envsubst.sh — after the base image's 10/20/30 scripts).
#
# ─────────────────────────────────────────────────────────────────────────────
# OPERATING MODES
# ─────────────────────────────────────────────────────────────────────────────
#
# SINGLE-APP MODE (default)
#   TIP_APPS is unset or empty.
#   One EPG upstream, one location block.
#   Variables:
#     TIP_API_PREFIX  — URL prefix matched and stripped before forwarding.
#                       Must start and end with /  (default: /api/)
#     TIP_EPG_HOST    — EPG container DNS name     (default: epg)
#     TIP_EPG_PORT    — EPG internal port           (default: 8081)
#     TIP_STATIC_ROOT — filesystem root for /       (default: /usr/share/nginx/html)
#
# MULTI-APP MODE
#   TIP_APPS is a comma-separated list of prefix:host:port triplets.
#   Each entry produces one location block routing a distinct prefix to a
#   distinct EPG instance.  TIP_API_PREFIX / TIP_EPG_HOST / TIP_EPG_PORT
#   are ignored when TIP_APPS is set.
#
#   Format:  TIP_APPS=/books/:books-epg:8081,/inventory/:inventory-epg:8081
#
#   Rules:
#     • prefix must start and end with /
#     • host is the container DNS name of the EPG instance
#     • port is the EPG internal port
#     • no spaces around commas or colons
#
#   Example routing:
#     /books/entities    →  http://books-epg:8081/entities
#     /inventory/items   →  http://inventory-epg:8081/items
#
#   Each location block gets the same method restriction (405) and
#   Content-Type guard (415) as single-app mode.
#
# ─────────────────────────────────────────────────────────────────────────────
# IMPORTANT — prefix and EPG's app.inbound.baseUri are independent:
#   TIP strips the prefix before the request reaches EPG.
#   EPG never sees the prefix.
# =============================================================================

set -e

TIP_STATIC_ROOT="${TIP_STATIC_ROOT:-/usr/share/nginx/html}"
CONF_OUT="/etc/nginx/conf.d/default.conf"

# ---------------------------------------------------------------------------
# Shared nginx fragments emitted into every location block
# ---------------------------------------------------------------------------
method_restriction() {
cat <<'NGINX'

        # Method restriction — 405 for anything outside EPG's supported set
        limit_except GET POST PUT PATCH DELETE HEAD OPTIONS {
            deny all;
        }

        # Content-Type guard — POST/PUT/PATCH must declare application/json
        if ($request_method ~ ^(POST|PUT|PATCH)$) {
            set $check_ct "1";
        }
        if ($http_content_type !~ "^application/json") {
            set $check_ct "${check_ct}1";
        }
        if ($check_ct = "11") {
            return 415;
        }
NGINX
}

static_location() {
    local root="$1"
cat <<NGINX

    # Static assets (UI mount point) — 404 when index.html is not mounted
    location / {
        root  ${root};
        try_files /index.html =404;
    }
NGINX
}

server_header() {
cat <<'NGINX'
server {
    listen 80;
    server_name _;

NGINX
}

server_footer() {
cat <<'NGINX'
}
NGINX
}

location_block() {
    local prefix="$1"
    local host="$2"
    local port="$3"
cat <<NGINX
    location ${prefix} {
$(method_restriction)
        proxy_pass http://${host}:${port}/;
    }
NGINX
}

# ---------------------------------------------------------------------------
# MULTI-APP MODE
# ---------------------------------------------------------------------------
if [ -n "${TIP_APPS}" ]; then
    echo "[TIP] Mode: MULTI-APP"
    echo "[TIP]   TIP_APPS = ${TIP_APPS}"

    {
        server_header

        # Parse TIP_APPS — comma-separated prefix:host:port triplets
        echo "${TIP_APPS}" | tr ',' '\n' | while IFS=: read -r prefix host port; do
            prefix=$(echo "$prefix" | tr -d ' ')
            host=$(echo "$host"   | tr -d ' ')
            port=$(echo "$port"   | tr -d ' ')
            echo "[TIP]   app: ${prefix} → ${host}:${port}" >&2
            location_block "$prefix" "$host" "$port"
        done

        static_location "${TIP_STATIC_ROOT}"
        server_footer
    } > "${CONF_OUT}"

    echo "[TIP] Generated ${CONF_OUT} (multi-app, $(echo "${TIP_APPS}" | tr ',' '\n' | wc -l) apps)"

# ---------------------------------------------------------------------------
# SINGLE-APP MODE (default)
# ---------------------------------------------------------------------------
else
    TIP_API_PREFIX="${TIP_API_PREFIX:-/api/}"
    TIP_EPG_HOST="${TIP_EPG_HOST:-epg}"
    TIP_EPG_PORT="${TIP_EPG_PORT:-8081}"

    export TIP_API_PREFIX TIP_EPG_HOST TIP_EPG_PORT TIP_STATIC_ROOT

    echo "[TIP] Mode: SINGLE-APP"
    echo "[TIP]   TIP_API_PREFIX = ${TIP_API_PREFIX}"
    echo "[TIP]   TIP_EPG_HOST   = ${TIP_EPG_HOST}:${TIP_EPG_PORT}"

    for tmpl in /etc/nginx/conf.d.tmpl/*.conf.tmpl; do
        dest="/etc/nginx/conf.d/$(basename "${tmpl%.tmpl}")"
        envsubst '${TIP_API_PREFIX} ${TIP_EPG_HOST} ${TIP_EPG_PORT} ${TIP_STATIC_ROOT}' \
            < "$tmpl" > "$dest"
        echo "[TIP]   $tmpl → $dest"
    done
fi

echo "[TIP] Configuration ready. Nginx will start now."
