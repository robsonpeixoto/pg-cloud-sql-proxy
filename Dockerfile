# syntax=docker/dockerfile:1
# Literal tags and digests, not ARGs, so Dependabot can bump them.
FROM gcr.io/cloud-sql-connectors/cloud-sql-proxy:2.28.2@sha256:e2f76afa419dafa07229fdfe7dfaf5814f68c6e4b82658669ef187d90c9c55d0 AS proxy

FROM debian:13.8-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl gnupg \
    && curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg \
        | gpg --dearmor -o /usr/share/keyrings/cloud.google.gpg \
    && echo "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" \
        > /etc/apt/sources.list.d/google-cloud-sdk.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends google-cloud-cli postgresql-client python3-venv tini \
    && apt-get purge -y --auto-remove curl gnupg \
    && rm -rf /var/lib/apt/lists/*

# A venv, not apt: Debian does not package harlequin. requirements.txt pins it
# so Dependabot can bump it.
COPY requirements.txt /tmp/requirements.txt
RUN python3 -m venv /opt/harlequin \
    && /opt/harlequin/bin/pip install --no-cache-dir -r /tmp/requirements.txt \
    && ln -s /opt/harlequin/bin/harlequin /usr/local/bin/harlequin \
    && rm /tmp/requirements.txt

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

# -g sends signals to the whole process group, so docker stop reaches the
# client too and the entrypoint can revoke the login before the container stops.
ENTRYPOINT ["/usr/bin/tini", "-g", "--", "/usr/local/bin/entrypoint.sh"]
CMD ["psql"]
