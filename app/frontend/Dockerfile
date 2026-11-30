## Static site: there is no build step, so a single stage is enough.
# nginx-unprivileged runs as uid 101 and listens on 8080 (no root, no port 80).
FROM nginxinc/nginx-unprivileged:1.30-alpine

# NGINX_ENTRYPOINT_LOCAL_RESOLVERS makes the entrypoint export NGINX_LOCAL_RESOLVERS
# (the nameservers from /etc/resolv.conf) for the template's resolver line.
ENV APP_VERSION=dev \
    API_UPSTREAM=api:8000 \
    NGINX_ENTRYPOINT_LOCAL_RESOLVERS=1

COPY nginx/default.conf.template /etc/nginx/templates/default.conf.template
COPY html/ /usr/share/nginx/html/

EXPOSE 8080
HEALTHCHECK --interval=15s --timeout=3s --start-period=5s \
  CMD wget -q -O /dev/null http://127.0.0.1:8080/healthz || exit 1
