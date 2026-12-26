#!/usr/bin/env bash
# Builds the TypeType AIO image for one TypeType version.
#
#   tools/build.sh [-t IMAGE:TAG] [--prepare-only] [VERSION]
#
# VERSION is a TypeType version such as 1.24.1. Without one, the newest.
# Needs bash, git and docker, which an Unraid server has.
#
# The script reads, from the official files of that version, which images make
# up TypeType. It stops when TypeType changed something this image would not
# follow by itself: a new service, a new volume, another PostgreSQL generation.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UPSTREAM_URL="https://github.com/TypeType-Video/TypeType.git"
DOCKER_CLI_IMAGE="${DOCKER_CLI_IMAGE:-docker:29-cli}"
# The PostgreSQL generation the data of the users is in. Another one cannot
# read their files: see MAINTENANCE.md before changing this number.
EXPECTED_PG_MAJOR=17
KNOWN_SERVICES="dragonfly garage postgres typetype typetype-downloader typetype-init typetype-live typetype-recommender typetype-server typetype-token"
KNOWN_VOLUMES="garage_config garage_data garage_meta postgres_data recommender_models typetype_secrets"

tag="typetype-aio:test"
prepare_only=0
version=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -t) tag="$2"; shift 2 ;;
    --prepare-only) prepare_only=1; shift ;;
    -h | --help) sed -n '2,12p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) version="${1#v}"; shift ;;
  esac
done

say() { printf '[build] %s\n' "$*"; }
fail() { printf '[build] ERROR: %s\n' "$*" >&2; exit 1; }

if [[ -z "${version}" ]]; then
  version="$(git ls-remote --tags --refs "${UPSTREAM_URL}" 'v*' | sed 's#.*refs/tags/v##' |
    grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)"
  [[ -n "${version}" ]] || fail "Could not find the newest TypeType version."
fi
[[ "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Not a TypeType version: ${version}"
say "TypeType ${version}"

build="${ROOT}/build"
rm -rf "${build:?}/upstream" "${build:?}/meta" "${build:?}/src"
mkdir -p "${build}/upstream/scripts" "${build}/meta"
git clone --quiet --depth 1 --branch "v${version}" "${UPSTREAM_URL}" "${build}/src"
for file in docker-compose.yml docker-compose.arm64.yml docker-compose.recommender.yml docker-compose.twitch.yml .env.example LICENSE; do
  cp "${build}/src/${file}" "${build}/upstream/${file}"
done
for file in initialize-stack.sh bootstrap-garage.sh bootstrap-env.sh; do
  cp "${build}/src/scripts/${file}" "${build}/upstream/scripts/${file}"
done
rm -rf "${build:?}/src"
printf '%s\n' "${version}" >"${build}/VERSION"

# Docker Compose reads the official files; it starts nothing.
compose() {
  docker run --rm -e "TYPETYPE_VERSION=${version}" -v "${build}/upstream:/stack:ro" -w /stack \
    "${DOCKER_CLI_IMAGE}" docker compose --project-name typetype --env-file .env.example "$@"
}
all_files=(-f docker-compose.yml -f docker-compose.recommender.yml -f docker-compose.twitch.yml --profile init)

services="$(compose "${all_files[@]}" config --services | sort | tr '\n' ' ')"
[[ "${services% }" == "${KNOWN_SERVICES}" ]] ||
  fail "TypeType ${version} has other services than this image knows. Expected: ${KNOWN_SERVICES}. Found: ${services}"
volumes="$(compose "${all_files[@]}" config --volumes | sort | tr '\n' ' ')"
[[ "${volumes% }" == "${KNOWN_VOLUMES}" ]] ||
  fail "TypeType ${version} has other volumes than this image knows. Expected: ${KNOWN_VOLUMES}. Found: ${volumes}"

images="$(compose "${all_files[@]}" config --images)"
redis_images="$(compose -f docker-compose.yml -f docker-compose.arm64.yml config --images)"
pick() {
  local found
  found="$(grep -E "$2" <<<"$1" | sort -u)"
  [[ -n "${found}" && "$(wc -l <<<"${found}")" -eq 1 ]] || fail "Expected one image matching '$2', found: ${found:-none}"
  printf '%s' "${found}"
}
declare -A image=(
  [typetype]="$(pick "${images}" '/typetype:')"
  [typetype-server]="$(pick "${images}" '/typetype-server[^/:]*:')"
  [typetype-token]="$(pick "${images}" '/typetype-token:')"
  [typetype-downloader]="$(pick "${images}" '/typetype-downloader:')"
  [typetype-live]="$(pick "${images}" '/typetype-live:')"
  [typetype-recommender]="$(pick "${images}" '/typetype-signals:')"
  [postgres]="$(pick "${images}" 'pgvector')"
  [garage]="$(pick "${images}" 'garage')"
  [dragonfly]="$(pick "${images}" 'dragonfly')"
  [redis]="$(pick "${redis_images}" '^(docker\.io/)?(library/)?redis:')"
)

: >"${build}/images.txt"
for name in typetype typetype-server typetype-token typetype-downloader typetype-live typetype-recommender postgres garage dragonfly redis; do
  say "${name}: ${image[${name}]}"
  docker pull --quiet --platform linux/amd64 "${image[${name}]}" >/dev/null
  docker image inspect --format '{{json .Config}}' "${image[${name}]}" >"${build}/meta/${name}.json"
  printf '%s %s %s\n' "${name}" "${image[${name}]}" \
    "$(docker image inspect --format '{{index .RepoDigests 0}}' "${image[${name}]}" 2>/dev/null || true)" >>"${build}/images.txt"
done

pg_major="$(tr ',' '\n' <"${build}/meta/postgres.json" | sed -n 's/.*"PG_MAJOR=\([0-9]*\)".*/\1/p' | head -n 1)"
[[ "${pg_major}" == "${EXPECTED_PG_MAJOR}" ]] ||
  fail "TypeType ${version} comes with PostgreSQL ${pg_major:-unknown}, and the data of the users is in PostgreSQL ${EXPECTED_PG_MAJOR}. Nothing is built: the data has to be converted first."

if [[ ${prepare_only} -eq 1 ]]; then
  say "Prepared ${build}."
  exit 0
fi

aio_version="$("${ROOT}/tools/changelog.sh" version 2>/dev/null || echo dev)"
say "Building ${tag}..."
docker build -t "${tag}" \
  --build-arg "WEB_IMAGE=${image[typetype]}" \
  --build-arg "SERVER_IMAGE=${image[typetype-server]}" \
  --build-arg "TOKEN_IMAGE=${image[typetype-token]}" \
  --build-arg "DOWNLOADER_IMAGE=${image[typetype-downloader]}" \
  --build-arg "LIVE_IMAGE=${image[typetype-live]}" \
  --build-arg "RECOMMENDER_IMAGE=${image[typetype-recommender]}" \
  --build-arg "POSTGRES_IMAGE=${image[postgres]}" \
  --build-arg "GARAGE_IMAGE=${image[garage]}" \
  --build-arg "REDIS_IMAGE=${image[redis]}" \
  --build-arg "DRAGONFLY_IMAGE=${image[dragonfly]}" \
  --build-arg "DOCKER_CLI_IMAGE=${DOCKER_CLI_IMAGE}" \
  --build-arg "AIO_VERSION=${aio_version}" \
  --build-arg "AIO_REVISION=$(git -C "${ROOT}" rev-parse HEAD 2>/dev/null || echo dev)" \
  "${ROOT}"
say "Done: ${tag} holds TypeType ${version}."
