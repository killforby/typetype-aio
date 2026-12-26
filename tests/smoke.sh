#!/usr/bin/env bash
# Starts the image for real and checks that TypeType answers, with each cache.
#
#   tests/smoke.sh IMAGE:TAG
#
# For each cache (redis, then dragonfly): a first start on empty folders, a
# stop, and a second start on the data of the first. The image is not
# published when this fails. Needs bash, docker and curl.
set -euo pipefail

image="${1:?usage: tests/smoke.sh IMAGE:TAG}"
name="typetype-aio-smoke-$$"
work="$(mktemp -d)"
wait_seconds="${SMOKE_WAIT_SECONDS:-420}"

say() { printf '[smoke] %s\n' "$*"; }
cleanup() {
  docker rm -f "${name}" >/dev/null 2>&1 || true
  # The services wrote there under their own users.
  docker run --rm -v "${work}:/work" --entrypoint /bin/sh "${image}" -c 'find /work -mindepth 1 -delete' >/dev/null 2>&1 || true
  rmdir "${work}" 2>/dev/null || true
}
trap cleanup EXIT
fail() {
  printf '[smoke] FAILED: %s\n' "$*" >&2
  docker logs --tail 150 "${name}" 2>&1 | sed 's/^/    /' >&2 || true
  exit 1
}

wait_healthy() {
  local deadline=$(($(date +%s) + wait_seconds))
  while (($(date +%s) < deadline)); do
    [[ "$(docker inspect --format '{{.State.Running}}' "${name}" 2>/dev/null)" == "true" ]] ||
      fail "the container stopped by itself ($1)"
    if docker exec "${name}" tt health >/dev/null 2>&1; then return 0; fi
    sleep 3
  done
  fail "TypeType does not answer after ${wait_seconds} seconds ($1)"
}

check_pages() {
  local port
  port="$(docker port "${name}" 80/tcp | head -n 1 | sed 's/.*://')"
  curl -fsS --max-time 20 -o /dev/null "http://127.0.0.1:${port}/" || fail "the home page does not load ($1)"
  curl -fsS --max-time 20 -o /dev/null "http://127.0.0.1:${port}/api/health" || fail "the server does not answer through the web port ($1)"
}

for cache in redis dragonfly; do
  data="${work}/${cache}"
  mkdir -p "${data}/config" "${data}/postgres" "${data}/backups" "${data}/downloads" "${data}/models"
  say "First start with ${cache}..."
  docker run -d --name "${name}" --shm-size=1g -p 127.0.0.1::80 \
    -e "CACHE_ENGINE=${cache}" -e RECOMMENDER_ENABLED=false \
    -v "${data}/config:/config" \
    -v "${data}/postgres:/srv/postgres/var/lib/postgresql/data" \
    -v "${data}/backups:/backups" \
    -v "${data}/downloads:/downloads" \
    -v "${data}/models:/srv/typetype-recommender/models" \
    "${image}" >/dev/null
  wait_healthy "${cache}, first start"
  check_pages "${cache}, first start"
  # The log is read whole before it is searched: a search that stops at the
  # first match would cut "docker logs" short, which counts as a failure.
  log="$(docker logs "${name}" 2>&1 || true)"
  if grep -q 'stopped (code' <<<"${log}"; then
    fail "a service stopped and was started again (${cache}, first start)"
  fi

  say "Stop, then second start on the same data..."
  docker stop -t 30 "${name}" >/dev/null
  log="$(docker logs "${name}" 2>&1 || true)"
  grep -q 'database system is shut down' <<<"${log}" ||
    fail "PostgreSQL was not closed properly (${cache})"
  docker start "${name}" >/dev/null
  wait_healthy "${cache}, second start"
  check_pages "${cache}, second start"
  docker rm -f "${name}" >/dev/null
  say "${cache}: ok"
done
say "All good: ${image}"
