# syntax=docker/dockerfile:1
# TypeType AIO: a small launcher that installs and updates the official
# TypeType stack through the Docker socket. Unofficial, not affiliated with
# TypeType. The TypeType containers themselves are the official images.

ARG TYPETYPE_VERSION=1.24.1
ARG DOCKER_CLI_IMAGE=docker:29-cli

# The official stack files (Compose files and init scripts) of that version.
FROM alpine:3.22 AS upstream
ARG TYPETYPE_VERSION
RUN apk add --no-cache git
RUN git clone --depth 1 --branch "v${TYPETYPE_VERSION}" \
      https://github.com/TypeType-Video/TypeType.git /src \
 && mkdir -p /upstream/scripts \
 && cp /src/docker-compose.yml /src/docker-compose.arm64.yml /src/docker-compose.recommender.yml \
       /src/docker-compose.twitch.yml /src/.env.example /src/LICENSE /upstream/ \
 && cp /src/scripts/initialize-stack.sh /src/scripts/bootstrap-garage.sh \
       /src/scripts/bootstrap-env.sh /upstream/scripts/ \
 && printf '%s\n' "${TYPETYPE_VERSION}" > /upstream/VERSION

FROM ${DOCKER_CLI_IMAGE}
ARG TYPETYPE_VERSION
ARG AIO_VERSION=dev
ARG AIO_REVISION=dev

RUN apk add --no-cache bash coreutils findutils grep sed gzip openssl iproute2 tini tzdata

COPY --from=upstream /upstream /opt/typetype-aio/upstream
COPY rootfs/ /
RUN chmod 755 /usr/local/bin/tt /opt/typetype-aio/lib.sh \
 && chmod 755 /opt/typetype-aio/upstream/scripts/*.sh

ENV TYPETYPE_AIO_VERSION=${AIO_VERSION} \
    TYPETYPE_AIO_REVISION=${AIO_REVISION}

LABEL io.github.typetype-aio.role="launcher" \
      org.opencontainers.image.title="TypeType AIO" \
      org.opencontainers.image.description="Unofficial launcher that installs and updates the official TypeType stack" \
      org.opencontainers.image.version="${TYPETYPE_VERSION}" \
      org.opencontainers.image.revision="${AIO_REVISION}" \
      io.github.typetype-aio.launcher-version="${AIO_VERSION}" \
      org.opencontainers.image.source="https://github.com/killforby/typetype-aio" \
      org.opencontainers.image.licenses="MIT"

VOLUME ["/config"]

HEALTHCHECK --interval=60s --timeout=20s --start-period=20m --retries=3 \
  CMD ["tt", "health"]

ENTRYPOINT ["/sbin/tini", "--", "tt"]
CMD ["launch"]
