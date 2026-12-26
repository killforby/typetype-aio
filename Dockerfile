# syntax=docker/dockerfile:1
# TypeType AIO: every TypeType service in one container. Unofficial, not
# affiliated with TypeType.
#
# Each official image is copied whole into /srv/<service>. Nothing is rebuilt:
# a new TypeType version only changes the image names below, which
# tools/build.sh reads from the official Compose files of that version.
# Build with tools/build.sh, not with "docker build" alone: the script also
# writes the folder "build" this file copies.

ARG WEB_IMAGE=ghcr.io/typetype-video/typetype:1.24.1
ARG SERVER_IMAGE=ghcr.io/typetype-video/typetype-server-go:1.24.1
ARG TOKEN_IMAGE=ghcr.io/typetype-video/typetype-token:1.24.1
ARG DOWNLOADER_IMAGE=ghcr.io/typetype-video/typetype-downloader:1.24.1
ARG LIVE_IMAGE=ghcr.io/typetype-video/typetype-live:1.24.1
ARG RECOMMENDER_IMAGE=ghcr.io/typetype-video/typetype-signals:1.24.1
ARG POSTGRES_IMAGE=pgvector/pgvector:pg17
ARG GARAGE_IMAGE=dxflrs/garage:v2.6.0
ARG REDIS_IMAGE=redis:7.4.12-alpine3.22
ARG DRAGONFLY_IMAGE=docker.dragonflydb.io/dragonflydb/dragonfly:v2.2.0
ARG DOCKER_CLI_IMAGE=docker:29-cli

FROM ${WEB_IMAGE} AS web
FROM ${SERVER_IMAGE} AS server
FROM ${DOWNLOADER_IMAGE} AS downloader
FROM ${LIVE_IMAGE} AS live
FROM ${RECOMMENDER_IMAGE} AS recommender
FROM ${POSTGRES_IMAGE} AS postgres
FROM ${GARAGE_IMAGE} AS garage
FROM ${REDIS_IMAGE} AS redis
FROM ${DRAGONFLY_IMAGE} AS dragonfly

# Docker Compose is only used to read the official Compose files.
FROM ${DOCKER_CLI_IMAGE} AS tools
RUN cp "$(find /usr -type f -name docker-compose | head -n 1)" /docker-compose

# The token service brings a whole browser: its image is the base, and the
# other services are added next to it.
FROM ${TOKEN_IMAGE}
ARG AIO_VERSION=dev
ARG AIO_REVISION=dev
USER root

RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      ca-certificates coreutils curl gzip jq openssl sed tini util-linux \
 && rm -rf /var/lib/apt/lists/*

COPY --from=tools /docker-compose /usr/local/bin/docker-compose
COPY --from=web / /srv/typetype
COPY --from=server / /srv/typetype-server
COPY --from=downloader / /srv/typetype-downloader
COPY --from=live / /srv/typetype-live
COPY --from=recommender / /srv/typetype-recommender
COPY --from=postgres / /srv/postgres
COPY --from=garage / /srv/garage
COPY --from=redis / /srv/redis
COPY --from=dragonfly / /srv/dragonfly

COPY build/ /opt/typetype-aio/build/
COPY rootfs/ /
RUN chmod 755 /usr/local/bin/tt /usr/local/bin/pg-tool /opt/typetype-aio/lib.sh \
 && for tool in psql pg_dump pg_isready; do ln -sf pg-tool "/usr/local/bin/${tool}"; done \
 && docker-compose version \
 && jq -e . /opt/typetype-aio/build/meta/*.json >/dev/null \
 && test -s /opt/typetype-aio/build/VERSION

ENV TYPETYPE_AIO_VERSION=${AIO_VERSION} \
    TYPETYPE_AIO_REVISION=${AIO_REVISION}

LABEL io.github.typetype-aio.role="single-container" \
      org.opencontainers.image.title="TypeType AIO" \
      org.opencontainers.image.description="Unofficial image that runs every TypeType service in one container" \
      org.opencontainers.image.source="https://github.com/killforby/typetype-aio" \
      org.opencontainers.image.licenses="MIT"

EXPOSE 80

HEALTHCHECK --interval=60s --timeout=20s --start-period=10m --retries=3 \
  CMD ["tt", "health"]

WORKDIR /
ENTRYPOINT ["/usr/bin/tini", "--", "tt"]
CMD ["launch"]
