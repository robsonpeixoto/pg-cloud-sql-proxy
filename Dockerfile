# syntax=docker/dockerfile:1
ARG CLOUD_SQL_PROXY_VERSION=2.28.2

FROM gcr.io/cloud-sql-connectors/cloud-sql-proxy:${CLOUD_SQL_PROXY_VERSION} AS proxy

FROM debian:trixie-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl gnupg \
    && curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg \
        | gpg --dearmor -o /usr/share/keyrings/cloud.google.gpg \
    && echo "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" \
        > /etc/apt/sources.list.d/google-cloud-sdk.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends google-cloud-cli pgcli postgresql-client tini \
    && apt-get purge -y --auto-remove curl gnupg \
    && rm -rf /var/lib/apt/lists/*

COPY --from=proxy /cloud-sql-proxy /usr/local/bin/cloud-sql-proxy
COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh

# Fixed non-root UID so the image never needs root, under Docker, rootless Docker or Podman.
RUN useradd --uid 10001 --create-home --shell /bin/bash app
USER 10001:10001
WORKDIR /home/app

ENV CLOUDSDK_CORE_DISABLE_USAGE_REPORTING=true \
    CLOUDSDK_COMPONENT_MANAGER_DISABLE_UPDATE_CHECK=true \
    PROXY_PORT=5432 \
    PRIVATE_IP=true

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
CMD ["psql"]
