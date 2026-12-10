# =============================================================================
# tarcinapp-ingress-proxy (TIP)
#
# Nginx-based edge proxy for the tarcinapp suite.
# Sits in front of EPG (/api/) and optionally ESG (/search/).
# Serves static UI assets for examples directly from /usr/share/nginx/html/.
#
# Build:
#   docker build -t tarcinapp/tarcinapp-ingress-proxy:latest .
#
# Runtime configuration is injected via environment variables at startup.
# The entrypoint runs envsubst over *.conf.tmpl files before nginx starts.
# =============================================================================

# -----------------------------------------------------------------------------
# Stage 1 — compile ngx_http_headers_more_filter_module against the exact
# nginx version used in the runtime image.  Binary compatibility is guaranteed
# because both stages use the same nginx:1.26-alpine base.
# -----------------------------------------------------------------------------
FROM nginx:1.26-alpine AS module-builder

RUN apk add --no-cache \
        gcc \
        g++ \
        make \
        openssl-dev \
        pcre-dev \
        zlib-dev \
        linux-headers \
        curl

# Fetch nginx source at the exact version running in the base image
RUN NGINX_VERSION=$(nginx -v 2>&1 | sed 's/.*\///') && \
    curl -fsSL "https://nginx.org/download/nginx-${NGINX_VERSION}.tar.gz" | tar -xz -C /tmp

# Fetch headers-more-nginx-module source
RUN curl -fsSL "https://github.com/openresty/headers-more-nginx-module/archive/refs/tags/v0.37.tar.gz" \
        | tar -xz -C /tmp

# Build the module only (no full nginx build)
RUN NGINX_VERSION=$(nginx -v 2>&1 | sed 's/.*\///') && \
    cd /tmp/nginx-${NGINX_VERSION} && \
    ./configure \
        --with-compat \
        --add-dynamic-module=/tmp/headers-more-nginx-module-0.37 && \
    make modules

# -----------------------------------------------------------------------------
# Stage 2 — runtime image
# -----------------------------------------------------------------------------
FROM nginx:1.26-alpine

# Install envsubst (ships with gettext)
RUN apk add --no-cache gettext

# Copy compiled headers-more module from builder stage
COPY --from=module-builder \
     /tmp/nginx-*/objs/ngx_http_headers_more_filter_module.so \
     /etc/nginx/modules/ngx_http_headers_more_filter_module.so

# Remove the default config — TIP provides its own
RUN rm /etc/nginx/conf.d/default.conf

# Copy main nginx.conf (http block, load_module, include conf.d/*.conf)
COPY conf/nginx.conf /etc/nginx/nginx.conf

# Copy route template(s)
COPY conf/conf.d/ /etc/nginx/conf.d.tmpl/

# Copy entrypoint — runs envsubst then hands off to nginx
COPY entrypoint.sh /docker-entrypoint.d/40-tip-envsubst.sh
RUN chmod +x /docker-entrypoint.d/40-tip-envsubst.sh

# Static UI assets — examples bind-mount their index.html here at runtime.
# The directory must exist in the image so the mount target is valid.
# Remove the default nginx welcome files so an unmounted / returns 404.
RUN mkdir -p /usr/share/nginx/html && \
    rm -f /usr/share/nginx/html/index.html /usr/share/nginx/html/50x.html

EXPOSE 80

CMD ["nginx", "-g", "daemon off;"]
