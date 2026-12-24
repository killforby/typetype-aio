#!/usr/bin/env bash
# TypeType AIO - shared functions of the launcher.
# Sourced by /usr/local/bin/tt. Unofficial project, not affiliated with TypeType.
# shellcheck shell=bash

AIO_HOME="${TYPETYPE_AIO_HOME:-/opt/typetype-aio}"
UPSTREAM_DIR="${AIO_HOME}/upstream"
CONFIG_DIR="${TYPETYPE_AIO_CONFIG_DIR:-/config}"
STACK_DIR="${CONFIG_DIR}/stack"
DATA_DIR="${CONFIG_DIR}/data"
ENV_FILE="${STACK_DIR}/.env"
AIO_COMPOSE_FILE="${STACK_DIR}/docker-compose.aio.yml"
USER_COMPOSE_FILE="${STACK_DIR}/docker-compose.override.yml"
CUSTOM_KEYS_FILE="${STACK_DIR}/.aio-custom-keys"
STOP_MARKER="${STACK_DIR}/.aio-stopping"

COMPOSE_PROJECT_NAME="${COMPOSE_PROJECT_NAME:-typetype-aio}"

LAUNCHER_LABEL="io.github.typetype-aio.role"
DEFAULT_ICON_URL="https://raw.githubusercontent.com/killforby/typetype-aio/main/icon.png"
DB_CHECK_MARKER="typetype-aio database check"

# Name of each container in the Docker tab: the prefix (TypeType unless
# CONTAINER_PREFIX says otherwise), a dash, and the word below. The names stay
# short on purpose: the Unraid dashboard cuts a long one. Inside the stack the
# containers still reach each other by the name of their service, on the left.
# The init job is not listed: it only lives for the few seconds it runs.
declare -A CONTAINER_SUFFIX=(
  [typetype]="Web"
  [typetype-server]="Server"
  [typetype-token]="Token"
  [typetype-downloader]="Downloader"
  [typetype-live]="Twitch"
  [typetype-recommender]="Recs"
  [postgres]="Database"
  [dragonfly]="Cache"
  [garage]="Storage"
)

# Folders the user can place where they want. For each: the mount point inside
# this container, and the place used under /config when nothing is mapped.
declare -A MOUNT_POINT=(
  [database]="${TYPETYPE_AIO_DATABASE_DIR:-/database}"
  [backups]="${TYPETYPE_AIO_BACKUPS_DIR:-/backups}"
  [downloads]="${TYPETYPE_AIO_DOWNLOADS_DIR:-/downloads}"
  [models]="${TYPETYPE_AIO_MODELS_DIR:-/models}"
)
declare -A FALLBACK_SUBDIR=(
  [database]="data/postgres"
  [backups]="backups"
  [downloads]="data/garage-data"
  [models]="data/recommender-models"
)
# Filled in by resolve_host_dirs: the folder as the host sees it, and as this
# container sees it.
declare -A HOST_DIR=()
declare -A LOCAL_DIR=()

# Settings of .env that the launcher writes on every start. A TT_ENV_ variable
# cannot replace them.
MANAGED_KEYS=(
  TYPETYPE_VERSION HOST_PORT_WEB ALLOWED_ORIGINS AUTH_ALLOW_INSECURE_COOKIES AUTH_SESSION_TTL_DAYS
  YOUTUBE_OUTBOUND_PROXY_URL DRAGONFLY_MAX_MEMORY DRAGONFLY_THREADS RECOMMENDER_ENABLED
  RECOMMENDER_MEMORY_LIMIT RECOMMENDER_STREAM_REQUESTS_PER_MINUTE RECOMMENDER_THREADS
  RECOMMENDER_DEFAULT_ALGORITHM TWITCH_ENABLED LIVE_SEGMENT_CACHE LIVE_MEMORY_LIMIT
  COMPOSE_FILE COMPOSE_PROJECT_NAME POSTGRES_DB POSTGRES_USER POSTGRES_PASSWORD POSTGRES_HOST
  DATABASE_URL DATABASE_USER DATABASE_PASSWORD DB_URL DB_USER DB_PASSWORD RECOMMENDER_DATABASE_URL
  DOWNLOADER_S3_ACCESS_KEY DOWNLOADER_S3_SECRET_KEY GARAGE_RPC_SECRET
  YOUTUBE_REMOTE_LOGIN_INTERNAL_TOKEN YOUTUBE_SESSION_ENCRYPTION_KEY BILIBILI_SESSION_ENCRYPTION_KEY
  AIO_DATABASE_MODE AIO_BACKUP_DIR AIO_BUNDLED_POSTGRES_DB AIO_BUNDLED_POSTGRES_USER AIO_BUNDLED_POSTGRES_PASSWORD
)

# Settings that TypeType Server reads from its own environment and that the
# official Compose file does not hand over: the launcher passes them when set.
SERVER_SETTINGS=(
  OIDC_ISSUER OIDC_CLIENT_ID OIDC_CLIENT_SECRET OIDC_PROVIDER_NAME OIDC_SCOPES OIDC_DISCOVERY_URL
  SUBSCRIPTION_FEED_MAX_CONCURRENT_FETCHES SUBSCRIPTION_FEED_FRESHNESS_SECONDS
  SUBSCRIPTION_FEED_ACTIVE_WINDOW_SECONDS YOUTUBE_EGRESS_GLUETUN_URL YOUTUBE_EGRESS_GLUETUN_API_KEY
  YOUTUBE_EGRESS_GLUETUN_SERVERS YOUTUBE_COMMENTS_FALLBACK_PROXY_URL
)

# Filled in by the functions below.
SELF_CONTAINER=""
HOST_CONFIG_DIR=""
HOST_NAME=""
HOST_IPS=()
HOST_PORT_STATE=""
INSECURE_COOKIES="true"
ICON_URL=""
NAME_PREFIX="TypeType"
WEB_PORT=""
STACK_VERSION=""
TWITCH_ON=0
RECOMMENDER_ON=0
REDIS_ON=1
CACHE_MEMORY="2gb"
ORIGINS=""
DB_MODE="bundled"
DB_HOST=""
DB_PORT="5432"
DB_NAME="typetype"
DB_USER="typetype"
DB_PASSWORD=""
RECOMMENDER_DB="typetype_recommender"
BACKUP_DIR="${CONFIG_DIR}/backups"
CLEAN_ENV=()
COMPOSE_CMD=()
# Extra environment for the containers, as three parallel lists.
EXTRA_ENV_SERVICE=()
EXTRA_ENV_KEY=()
EXTRA_ENV_VALUE=()

log() { printf '%s [typetype-aio] %s\n' "$(date '+%H:%M:%S')" "$*"; }
warn() { printf '%s [typetype-aio] WARNING: %s\n' "$(date '+%H:%M:%S')" "$*" >&2; }
die() {
  printf '%s [typetype-aio] ERROR: %s\n' "$(date '+%H:%M:%S')" "$*" >&2
  exit 1
}

is_true() {
  case "${1,,}" in
    1 | true | yes | on | y) return 0 ;;
    *) return 1 ;;
  esac
}

bundled_version() {
  cat "${UPSTREAM_DIR}/VERSION" 2>/dev/null || echo "unknown"
}

# --- Text helpers ------------------------------------------------------------

get_env_var() {
  local file="$1" key="$2"
  [[ -f "${file}" ]] || return 0
  grep "^${key}=" "${file}" | tail -n 1 | cut -d= -f2- || true
}

# Writes KEY=VALUE, replacing every existing line for KEY. The value goes
# through the environment so that no character in it is ever interpreted.
set_env_var() {
  local file="$1" key="$2" value="$3" tmp
  tmp="$(mktemp "${file}.tmp.XXXXXX")"
  K="${key}" V="${value}" awk '
    BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"]; done = 0 }
    index($0, k "=") == 1 { if (!done) { print k "=" v; done = 1 }; next }
    { print }
    END { if (!done) print k "=" v }
  ' "${file}" >"${tmp}"
  cat "${tmp}" >"${file}"
  rm -f "${tmp}"
}

unset_env_var() {
  local file="$1" key="$2" tmp
  tmp="$(mktemp "${file}.tmp.XXXXXX")"
  K="${key}" awk 'index($0, ENVIRON["K"] "=") != 1 { print }' "${file}" >"${tmp}"
  cat "${tmp}" >"${file}"
  rm -f "${tmp}"
}

# Sets KEY when a value is given. Without one, puts back the value TypeType
# ships with, or removes the line when TypeType has none.
set_or_reset_env_var() {
  local key="$1" value="$2"
  if [[ -n "${value}" ]]; then
    set_env_var "${ENV_FILE}" "${key}" "$(dotenv_quote "${value}")"
  elif grep -q "^${key}=" "${STACK_DIR}/.env.example"; then
    set_env_var "${ENV_FILE}" "${key}" "$(get_env_var "${STACK_DIR}/.env.example" "${key}")"
  else
    unset_env_var "${ENV_FILE}" "${key}"
  fi
}

# Quotes a value for a Compose .env file when it holds anything Compose could
# interpret (spaces, #, $, quotes).
dotenv_quote() {
  local value="$1"
  if [[ "${value}" =~ ^[A-Za-z0-9_.,:/@%+=~-]*$ ]]; then
    printf '%s' "${value}"
  elif [[ "${value}" != *"'"* ]]; then
    printf "'%s'" "${value}"
  else
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    value="${value//\$/\\\$}"
    printf '"%s"' "${value}"
  fi
}

# Quotes a string for the generated Compose file: YAML double quotes, and $$
# so that Compose does not try to substitute a variable.
yaml_quote() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//\$/\$\$}"
  printf '"%s"' "${value}"
}

# Percent-encodes a value for use inside a URL.
url_encode() {
  local value="$1" out="" char i
  local LC_ALL=C
  for ((i = 0; i < ${#value}; i++)); do
    char="${value:i:1}"
    case "${char}" in
      [A-Za-z0-9._~-]) out+="${char}" ;;
      *) out+="$(printf '%%%02X' "'${char}")" ;;
    esac
  done
  printf '%s' "${out}"
}

generate_hex() {
  openssl rand -hex "$1"
}

is_valid_port() {
  [[ "$1" =~ ^[0-9]+$ ]] && (($1 >= 1 && $1 <= 65535))
}

in_list() {
  local needle="$1" item
  shift
  for item in "$@"; do
    [[ "${item}" == "${needle}" ]] && return 0
  done
  return 1
}

# --- Docker and self detection -----------------------------------------------

require_docker() {
  if [[ -z "${TYPETYPE_AIO_SKIP_SOCKET_CHECK:-}" && ! -S /var/run/docker.sock ]]; then
    die "/var/run/docker.sock is not mounted. This container drives Docker: map /var/run/docker.sock to /var/run/docker.sock."
  fi
  docker version --format '{{.Server.Version}}' >/dev/null 2>&1 || die "Cannot talk to Docker through /var/run/docker.sock."
  docker compose version >/dev/null 2>&1 || die "The Docker Compose plugin is missing from this image."
}

# Compose fills in the stack definition from the .env file, but a variable of
# its own environment wins over the file. The settings of this container carry
# the same names as some of them (an empty TYPETYPE_VERSION, "auto" for the
# cookies): Compose must never see them, so it always runs in an environment
# that holds nothing but what Docker itself needs.
build_clean_env() {
  local name
  CLEAN_ENV=("PATH=${PATH}" "HOME=${HOME:-/root}"
    "COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME}" "COMPOSE_ANSI=never"
    "COMPOSE_PROGRESS=plain" "COMPOSE_MENU=false")
  for name in DOCKER_HOST DOCKER_CONFIG DOCKER_CONTEXT DOCKER_TLS_VERIFY DOCKER_CERT_PATH DOCKER_API_VERSION \
    ${TYPETYPE_AIO_KEEP_ENV:-}; do
    [[ -n "${!name:-}" ]] && CLEAN_ENV+=("${name}=${!name}")
  done
  return 0
}

detect_self() {
  local id
  [[ -z "${SELF_CONTAINER}" ]] || return 0
  if [[ -n "${TYPETYPE_AIO_SELF:-}" ]]; then
    SELF_CONTAINER="${TYPETYPE_AIO_SELF}"
    return 0
  fi
  id="$(cat /etc/hostname 2>/dev/null || true)"
  if [[ -n "${id}" ]] && docker inspect --type container "${id}" >/dev/null 2>&1; then
    SELF_CONTAINER="${id}"
    return 0
  fi
  # Unraid tells every container its own name.
  if [[ -n "${HOST_CONTAINERNAME:-}" ]] && docker inspect --type container "${HOST_CONTAINERNAME}" >/dev/null 2>&1; then
    SELF_CONTAINER="${HOST_CONTAINERNAME}"
    return 0
  fi
  local ids=()
  mapfile -t ids < <(docker ps -q --filter "label=${LAUNCHER_LABEL}=launcher" 2>/dev/null)
  if [[ ${#ids[@]} -eq 1 ]]; then
    SELF_CONTAINER="${ids[0]}"
    return 0
  fi
  return 1
}

# Host path behind a mount point of this container.
mount_source() {
  [[ -n "${SELF_CONTAINER}" ]] || return 0
  docker inspect --type container "${SELF_CONTAINER}" \
    --format "{{range .Mounts}}{{if eq .Destination \"$1\"}}{{.Source}}{{end}}{{end}}" 2>/dev/null || true
}

# The stack containers are created by the Docker daemon of the host, so every
# folder they use has to be given as a path on the host, not as a path inside
# this container.
resolve_host_dirs() {
  local name given source
  detect_self || warn "Could not identify this container through Docker."

  HOST_CONFIG_DIR="${TYPETYPE_AIO_HOST_CONFIG:-}"
  [[ -n "${HOST_CONFIG_DIR}" ]] || HOST_CONFIG_DIR="$(mount_source "${CONFIG_DIR}")"
  [[ -n "${HOST_CONFIG_DIR}" ]] || die "Cannot find the host folder mapped to ${CONFIG_DIR}. Map a host folder to ${CONFIG_DIR}, or set TYPETYPE_AIO_HOST_CONFIG to its path on the host."
  HOST_CONFIG_DIR="${HOST_CONFIG_DIR%/}"
  [[ "${HOST_CONFIG_DIR}" == /* ]] || die "The host folder of ${CONFIG_DIR} must be an absolute path, got '${HOST_CONFIG_DIR}'."
  if [[ "${HOST_CONFIG_DIR}" == /var/lib/docker/volumes/* ]]; then
    warn "${CONFIG_DIR} is a Docker volume, not a host folder. The data would be lost with the Docker image file. Map ${CONFIG_DIR} to a folder such as /mnt/user/appdata/typetype-aio."
  fi

  for name in database backups downloads models; do
    given="TYPETYPE_AIO_HOST_${name^^}"
    source="${!given:-}"
    [[ -n "${source}" ]] || source="$(mount_source "${MOUNT_POINT[${name}]}")"
    if [[ -n "${source}" ]]; then
      source="${source%/}"
      [[ "${source}" == /* ]] || die "The host folder of ${MOUNT_POINT[${name}]} must be an absolute path, got '${source}'."
      HOST_DIR[${name}]="${source}"
      LOCAL_DIR[${name}]="${MOUNT_POINT[${name}]}"
    else
      HOST_DIR[${name}]="${HOST_CONFIG_DIR}/${FALLBACK_SUBDIR[${name}]}"
      LOCAL_DIR[${name}]="${CONFIG_DIR}/${FALLBACK_SUBDIR[${name}]}"
    fi
  done
  BACKUP_DIR="${LOCAL_DIR[backups]}"
}

# Looks at the host network from a short-lived helper container: host name,
# IPv4 addresses, and whether the web port is already taken.
probe_host() {
  local image out line name addr port_state="" probe_port="$1"
  HOST_NAME=""
  HOST_IPS=()
  HOST_PORT_STATE=""
  if is_true "${AUTO_DETECT_ORIGINS:-true}" && detect_self; then
    image="$(docker inspect --type container "${SELF_CONTAINER}" --format '{{.Image}}' 2>/dev/null || true)"
    if [[ -n "${image}" ]]; then
      # shellcheck disable=SC2016
      out="$(timeout 45 docker run --rm --network host --uts host \
        --label "${LAUNCHER_LABEL}=probe" --entrypoint /bin/bash "${image}" -c '
          echo "name $(hostname)"
          ip -4 -o addr show scope global 2>/dev/null | while read -r _ dev _ cidr _; do echo "addr ${dev} ${cidr%%/*}"; done
          if (exec 3<>"/dev/tcp/127.0.0.1/$0") 2>/dev/null; then echo "port busy"; else echo "port free"; fi
        ' "${probe_port}" 2>/dev/null || true)"
      while read -r line; do
        case "${line}" in
          "name "*)
            name="${line#name }"
            [[ "${name}" =~ ^[A-Za-z0-9.-]+$ ]] && HOST_NAME="${name,,}"
            ;;
          "addr "*)
            read -r _ name addr <<<"${line}"
            [[ "${name}" =~ ^(lo|docker[0-9]*|br-[0-9a-f]{12}|veth.*|virbr.*|shim-.*)$ ]] && continue
            [[ "${addr}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && HOST_IPS+=("${addr}")
            ;;
          "port "*) port_state="${line#port }" ;;
        esac
      done <<<"${out}"
    fi
  fi
  # Unraid also gives the name of the server, in case the helper could not run.
  if [[ -z "${HOST_NAME}" && "${HOST_HOSTNAME:-}" =~ ^[A-Za-z0-9.-]+$ ]]; then
    HOST_NAME="${HOST_HOSTNAME,,}"
  fi
  # shellcheck disable=SC2034
  HOST_PORT_STATE="${port_state}"
}

# --- Settings ----------------------------------------------------------------

# Turns "https://tv.example.com/watch/" into "https://tv.example.com".
normalize_origin() {
  local raw="${1,,}"
  raw="${raw//[[:space:]]/}"
  if [[ "${raw}" =~ ^(https?://[^/?#]+) ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  fi
}

origin_for() {
  local host="$1" port="$2"
  if [[ "${port}" == "80" ]]; then
    printf 'http://%s' "${host}"
  else
    printf 'http://%s:%s' "${host}" "${port}"
  fi
}

# Builds the list of browser origins the server accepts. An origin that is not
# in the list gets an empty 403 on sign-in, so the launcher adds every address
# the host can be reached at, plus the ones given in TYPETYPE_URL.
build_origins() {
  local port="$1" list=() seen="," item origin user_http=0 user_https=0
  local raw_items=()
  IFS=',' read -ra raw_items <<<"${TYPETYPE_URL:-}"
  for item in "${raw_items[@]}"; do
    origin="$(normalize_origin "${item}")"
    if [[ -z "${origin}" ]]; then
      [[ -z "${item//[[:space:]]/}" ]] || warn "TYPETYPE_URL: '${item}' is not an http(s) address, ignored."
      continue
    fi
    [[ "${origin}" == https://* ]] && user_https=1
    [[ "${origin}" == http://* ]] && user_http=1
    list+=("${origin}")
  done
  list+=("$(origin_for localhost "${port}")" "$(origin_for 127.0.0.1 "${port}")")
  for item in "${HOST_IPS[@]}"; do
    list+=("$(origin_for "${item}" "${port}")")
  done
  if [[ -n "${HOST_NAME}" ]]; then
    list+=("$(origin_for "${HOST_NAME}" "${port}")")
    [[ "${HOST_NAME}" == *.* ]] || list+=("$(origin_for "${HOST_NAME}.local" "${port}")")
  fi
  ORIGINS=""
  for item in "${list[@]}"; do
    [[ "${seen}" == *",${item},"* ]] && continue
    seen="${seen}${item},"
    ORIGINS="${ORIGINS:+${ORIGINS},}${item}"
  done

  # Plain HTTP on a home network needs cookies without the Secure flag. "auto"
  # keeps them strict only when every address given by the user is HTTPS.
  case "${AUTH_ALLOW_INSECURE_COOKIES:-auto}" in
    auto | "")
      if [[ ${user_https} -eq 1 && ${user_http} -eq 0 ]]; then
        INSECURE_COOKIES="false"
      else
        INSECURE_COOKIES="true"
      fi
      ;;
    *)
      if is_true "${AUTH_ALLOW_INSECURE_COOKIES}"; then INSECURE_COOKIES="true"; else INSECURE_COOKIES="false"; fi
      ;;
  esac
}

load_settings() {
  WEB_PORT="${TYPETYPE_WEB_PORT:-8082}"
  is_valid_port "${WEB_PORT}" || die "TYPETYPE_WEB_PORT must be a port between 1 and 65535, got '${WEB_PORT}'."
  STACK_VERSION="${TYPETYPE_VERSION:-}"
  [[ -n "${STACK_VERSION}" ]] || STACK_VERSION="$(bundled_version)"
  [[ "${STACK_VERSION}" =~ ^[A-Za-z0-9._-]+$ ]] || die "TYPETYPE_VERSION holds unexpected characters: '${STACK_VERSION}'."
  NAME_PREFIX="${CONTAINER_PREFIX:-TypeType}"
  [[ "${NAME_PREFIX}" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,31}$ ]] ||
    die "CONTAINER_PREFIX may hold up to 32 letters, digits, dots, dashes and underscores, and starts with a letter or a digit, got '${NAME_PREFIX}'."
  TWITCH_ON=0
  RECOMMENDER_ON=0
  is_true "${TWITCH_ENABLED:-true}" && TWITCH_ON=1
  is_true "${RECOMMENDER_ENABLED:-true}" && RECOMMENDER_ON=1

  case "${CACHE_ENGINE:-redis}" in
    redis | "") REDIS_ON=1 ;;
    dragonfly) REDIS_ON=0 ;;
    *) die "CACHE_ENGINE must be redis or dragonfly, got '${CACHE_ENGINE}'." ;;
  esac
  CACHE_MEMORY="${DRAGONFLY_MAX_MEMORY:-2gb}"
  [[ "${CACHE_MEMORY}" =~ ^[0-9]+[A-Za-z]*$ ]] || die "The cache memory must look like 2gb or 512mb, got '${CACHE_MEMORY}'."

  case "${DATABASE_MODE:-bundled}" in
    bundled | "") DB_MODE="bundled" ;;
    external) DB_MODE="external" ;;
    *) die "DATABASE_MODE must be bundled or external, got '${DATABASE_MODE}'." ;;
  esac
  if [[ "${DB_MODE}" == "external" ]]; then
    DB_HOST="${DATABASE_HOST:-}"
    DB_PORT="${DATABASE_PORT:-5432}"
    DB_NAME="${DATABASE_NAME:-typetype}"
    DB_USER="${DATABASE_USER:-typetype}"
    DB_PASSWORD="${DATABASE_PASSWORD:-}"
    [[ -n "${DB_HOST}" ]] || die "DATABASE_MODE is external: give the address of your PostgreSQL server in DATABASE_HOST."
    [[ "${DB_HOST}" =~ ^[A-Za-z0-9.-]+$ ]] || die "DATABASE_HOST must be a host name or an IPv4 address, got '${DB_HOST}'."
    case "${DB_HOST,,}" in
      localhost | 127.* | 0.0.0.0)
        die "DATABASE_HOST is '${DB_HOST}', which for a container means the container itself. Use the IP address of the server that runs PostgreSQL."
        ;;
    esac
    is_valid_port "${DB_PORT}" || die "DATABASE_PORT must be a port between 1 and 65535, got '${DB_PORT}'."
    [[ "${DB_NAME}" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || die "DATABASE_NAME may hold letters, digits, dots, dashes and underscores, got '${DB_NAME}'."
    [[ -n "${DB_USER}" && "${DB_USER}" != *[[:space:]]* ]] || die "DATABASE_USER is empty or holds a space."
    [[ -n "${DB_PASSWORD}" ]] || die "DATABASE_MODE is external: give the password of the PostgreSQL user in DATABASE_PASSWORD."
    [[ "${DB_PASSWORD}" != *$'\n'* ]] || die "DATABASE_PASSWORD holds a line break."
  fi
  return 0
}

# --- Stack files -------------------------------------------------------------

prepare_dirs() {
  local models="${LOCAL_DIR[models]}"
  mkdir -p "${STACK_DIR}/scripts" "${BACKUP_DIR}" "${DATA_DIR}/secrets" "${DATA_DIR}/garage-config" \
    "${DATA_DIR}/garage-meta" "${LOCAL_DIR[downloads]}"
  # The launcher's own backup folder is closed to other users. A folder the
  # user mapped keeps the permissions they gave it; the files are private.
  if [[ "${BACKUP_DIR}" == "${CONFIG_DIR}/${FALLBACK_SUBDIR[backups]}" ]]; then
    chmod 700 "${BACKUP_DIR}" 2>/dev/null || true
  fi
  [[ "${DB_MODE}" != "bundled" ]] || mkdir -p "${LOCAL_DIR[database]}"
  if [[ ${RECOMMENDER_ON} -eq 1 ]]; then
    mkdir -p "${models}"
    # The recommender runs as user 10001 and has to write its model here. A
    # folder that already holds files is left as it is.
    if [[ -z "$(ls -A "${models}" 2>/dev/null)" ]]; then
      chown 10001:10001 "${models}" 2>/dev/null || true
    fi
  fi
}

# Copies the official stack files bundled in this image next to the .env file,
# exactly where the official scripts expect them.
sync_stack_files() {
  local file
  for file in docker-compose.yml docker-compose.arm64.yml docker-compose.recommender.yml docker-compose.twitch.yml .env.example; do
    [[ -f "${UPSTREAM_DIR}/${file}" ]] || die "The image is missing the official file ${file}."
    cp "${UPSTREAM_DIR}/${file}" "${STACK_DIR}/${file}"
  done
  for file in initialize-stack.sh bootstrap-garage.sh bootstrap-env.sh; do
    [[ -f "${UPSTREAM_DIR}/scripts/${file}" ]] || die "The image is missing the official script ${file}."
    cp "${UPSTREAM_DIR}/scripts/${file}" "${STACK_DIR}/scripts/${file}"
    chmod +x "${STACK_DIR}/scripts/${file}"
  done
}

compose_file_list() {
  local files="docker-compose.yml"
  # TypeType ships this file to run its cache on Redis instead of Dragonfly.
  # It is named after the ARM computers it was first meant for.
  [[ ${REDIS_ON} -eq 1 ]] && files="${files}:docker-compose.arm64.yml"
  [[ ${RECOMMENDER_ON} -eq 1 ]] && files="${files}:docker-compose.recommender.yml"
  [[ ${TWITCH_ON} -eq 1 ]] && files="${files}:docker-compose.twitch.yml"
  files="${files}:docker-compose.aio.yml"
  [[ -f "${USER_COMPOSE_FILE}" ]] && files="${files}:docker-compose.override.yml"
  printf '%s' "${files}"
}

build_compose_cmd() {
  local files=() file
  build_clean_env
  IFS=':' read -ra files <<<"$(compose_file_list)"
  COMPOSE_CMD=(env -i "${CLEAN_ENV[@]}" docker compose --project-directory "${STACK_DIR}" --env-file "${ENV_FILE}")
  for file in "${files[@]}"; do
    COMPOSE_CMD+=(-f "${STACK_DIR}/${file}")
  done
}

compose() {
  "${COMPOSE_CMD[@]}" "$@"
}

# Rebuilds the launcher's view of the stack from what the last start wrote, for
# the commands run with "docker exec".
load_runtime_state() {
  [[ -f "${ENV_FILE}" ]] || die "The stack has not been set up yet. Start the container first."
  RECOMMENDER_ON=0
  TWITCH_ON=0
  local files value
  files="$(get_env_var "${ENV_FILE}" "COMPOSE_FILE")"
  REDIS_ON=0
  [[ "${files}" == *docker-compose.arm64.yml* ]] && REDIS_ON=1
  [[ "${files}" == *docker-compose.recommender.yml* ]] && RECOMMENDER_ON=1
  [[ "${files}" == *docker-compose.twitch.yml* ]] && TWITCH_ON=1
  WEB_PORT="$(get_env_var "${ENV_FILE}" "HOST_PORT_WEB")"
  STACK_VERSION="$(get_env_var "${ENV_FILE}" "TYPETYPE_VERSION")"
  value="$(get_env_var "${ENV_FILE}" "AIO_DATABASE_MODE")"
  DB_MODE="${value:-bundled}"
  value="$(get_env_var "${ENV_FILE}" "AIO_BACKUP_DIR")"
  BACKUP_DIR="${value:-${CONFIG_DIR}/backups}"
  build_compose_cmd
}

# --- .env --------------------------------------------------------------------

# Returns 0 when the .env file was just created.
ensure_env_file() {
  local created=1 key line
  if [[ ! -f "${ENV_FILE}" ]]; then
    cp "${STACK_DIR}/.env.example" "${ENV_FILE}"
    created=0
  else
    # A newer TypeType can bring new settings: add the ones this file lacks.
    while IFS= read -r line; do
      [[ "${line}" =~ ^([A-Za-z_][A-Za-z0-9_]*)= ]] || continue
      key="${BASH_REMATCH[1]}"
      grep -q "^${key}=" "${ENV_FILE}" || printf '%s\n' "${line}" >>"${ENV_FILE}"
    done <"${STACK_DIR}/.env.example"
  fi
  chmod 600 "${ENV_FILE}"
  return ${created}
}

ensure_secrets() {
  local current
  current="$(get_env_var "${ENV_FILE}" "DOWNLOADER_S3_ACCESS_KEY")"
  if [[ -z "${current}" || "${current}" == "SET_ME_ACCESS_KEY" ]]; then
    set_env_var "${ENV_FILE}" "DOWNLOADER_S3_ACCESS_KEY" "GK$(generate_hex 12)"
  fi
  current="$(get_env_var "${ENV_FILE}" "DOWNLOADER_S3_SECRET_KEY")"
  if [[ -z "${current}" || "${current}" == "SET_ME_SECRET_KEY" ]]; then
    set_env_var "${ENV_FILE}" "DOWNLOADER_S3_SECRET_KEY" "$(generate_hex 32)"
  fi
  # The official script fills in the YouTube, BiliBili and Garage secrets.
  env -i "PATH=${PATH}" "HOME=${HOME:-/root}" "ENV_FILE=${ENV_FILE}" \
    bash "${STACK_DIR}/scripts/bootstrap-env.sh" | sed 's/^/    /'
}

# The database TypeType talks to: its own container, or a PostgreSQL the user
# already runs.
apply_database_settings() {
  local name user password
  set_env_var "${ENV_FILE}" "AIO_DATABASE_MODE" "${DB_MODE}"
  RECOMMENDER_DB="$(get_env_var "${ENV_FILE}" "RECOMMENDER_DATABASE")"
  RECOMMENDER_DB="${RECOMMENDER_DB:-typetype_recommender}"
  [[ "${RECOMMENDER_DB}" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || die "RECOMMENDER_DATABASE in .env holds unexpected characters."

  if [[ "${DB_MODE}" == "external" ]]; then
    set_env_var "${ENV_FILE}" "POSTGRES_DB" "${DB_NAME}"
    set_env_var "${ENV_FILE}" "POSTGRES_USER" "$(dotenv_quote "${DB_USER}")"
    set_env_var "${ENV_FILE}" "POSTGRES_PASSWORD" "$(dotenv_quote "${DB_PASSWORD}")"
    set_env_var "${ENV_FILE}" "POSTGRES_HOST" "${DB_HOST}"
    set_env_var "${ENV_FILE}" "DATABASE_URL" "jdbc:postgresql://${DB_HOST}:${DB_PORT}/${DB_NAME}"
    set_env_var "${ENV_FILE}" "DB_URL" "jdbc:postgresql://${DB_HOST}:${DB_PORT}/typetype_downloader"
    set_env_var "${ENV_FILE}" "RECOMMENDER_DATABASE_URL" \
      "postgresql://$(url_encode "${DB_USER}"):$(url_encode "${DB_PASSWORD}")@${DB_HOST}:${DB_PORT}/${RECOMMENDER_DB}"
  else
    # The name, user and password of the bundled database are kept apart, so
    # that a detour through an external database does not lose them.
    name="$(get_env_var "${ENV_FILE}" "AIO_BUNDLED_POSTGRES_DB")"
    user="$(get_env_var "${ENV_FILE}" "AIO_BUNDLED_POSTGRES_USER")"
    password="$(get_env_var "${ENV_FILE}" "AIO_BUNDLED_POSTGRES_PASSWORD")"
    if [[ -z "${password}" ]]; then
      if [[ -e "${LOCAL_DIR[database]}/PG_VERSION" ]]; then
        # A database from before this setting existed: keep what it was made with.
        name="$(get_env_var "${ENV_FILE}" "POSTGRES_DB")"
        user="$(get_env_var "${ENV_FILE}" "POSTGRES_USER")"
        password="$(get_env_var "${ENV_FILE}" "POSTGRES_PASSWORD")"
      else
        # No database yet: a random password, since PostgreSQL only takes the
        # password of .env when it creates its data.
        name="typetype"
        user="typetype"
        password="$(generate_hex 24)"
        log "Generated a database password."
      fi
      set_env_var "${ENV_FILE}" "AIO_BUNDLED_POSTGRES_DB" "${name:-typetype}"
      set_env_var "${ENV_FILE}" "AIO_BUNDLED_POSTGRES_USER" "${user:-typetype}"
      set_env_var "${ENV_FILE}" "AIO_BUNDLED_POSTGRES_PASSWORD" "${password:-typetype}"
    fi
    set_env_var "${ENV_FILE}" "POSTGRES_DB" "${name:-typetype}"
    set_env_var "${ENV_FILE}" "POSTGRES_USER" "${user:-typetype}"
    set_env_var "${ENV_FILE}" "POSTGRES_PASSWORD" "${password:-typetype}"
    for name in POSTGRES_HOST DATABASE_URL DB_URL RECOMMENDER_DATABASE_URL; do
      unset_env_var "${ENV_FILE}" "${name}"
    done
  fi
  for name in DATABASE_USER DATABASE_PASSWORD DB_USER DB_PASSWORD; do
    unset_env_var "${ENV_FILE}" "${name}"
  done
}

add_extra_env() {
  EXTRA_ENV_SERVICE+=("$1")
  EXTRA_ENV_KEY+=("$2")
  EXTRA_ENV_VALUE+=("$3")
}

# Lets the user reach any TypeType setting from the settings of this container:
#   TT_ENV_NAME=value         writes NAME=value to .env
#   TT_SERVER_NAME=value      gives NAME=value to the Server container
#   TT_TOKEN_, TT_DOWNLOADER_, TT_RECOMMENDER_, TT_LIVE_, TT_WEB_ likewise
collect_custom_settings() {
  local name key value service previous=() current=() item
  EXTRA_ENV_SERVICE=()
  EXTRA_ENV_KEY=()
  EXTRA_ENV_VALUE=()

  for name in "${SERVER_SETTINGS[@]}"; do
    [[ -n "${!name:-}" ]] && add_extra_env typetype-server "${name}" "${!name}"
  done

  [[ ! -f "${CUSTOM_KEYS_FILE}" ]] || mapfile -t previous <"${CUSTOM_KEYS_FILE}"
  while IFS= read -r name; do
    value="${!name}"
    if [[ "${value}" == *$'\n'* ]]; then
      warn "${name} holds a line break, ignored."
      continue
    fi
    case "${name}" in
      TT_ENV_*) service="" key="${name#TT_ENV_}" ;;
      TT_SERVER_*) service="typetype-server" key="${name#TT_SERVER_}" ;;
      TT_TOKEN_*) service="typetype-token" key="${name#TT_TOKEN_}" ;;
      TT_DOWNLOADER_*) service="typetype-downloader" key="${name#TT_DOWNLOADER_}" ;;
      TT_RECOMMENDER_*) service="typetype-recommender" key="${name#TT_RECOMMENDER_}" ;;
      TT_LIVE_*) service="typetype-live" key="${name#TT_LIVE_}" ;;
      TT_WEB_*) service="typetype" key="${name#TT_WEB_}" ;;
      *) continue ;;
    esac
    if [[ ! "${key}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
      warn "${name}: '${key}' is not a valid setting name, ignored."
      continue
    fi
    if [[ -z "${service}" ]]; then
      if in_list "${key}" "${MANAGED_KEYS[@]}"; then
        warn "${name}: ${key} is set by the launcher from its own settings, ignored."
        continue
      fi
      set_env_var "${ENV_FILE}" "${key}" "$(dotenv_quote "${value}")"
      current+=("${key}")
    else
      if [[ "${service}" == "typetype-recommender" && ${RECOMMENDER_ON} -eq 0 ]] ||
        [[ "${service}" == "typetype-live" && ${TWITCH_ON} -eq 0 ]]; then
        continue
      fi
      add_extra_env "${service}" "${key}" "${value}"
    fi
  done < <(compgen -v | grep -E '^TT_(ENV|SERVER|TOKEN|DOWNLOADER|RECOMMENDER|LIVE|WEB)_' || true)

  # A TT_ENV_ setting that was removed goes back to what TypeType ships with.
  for item in "${previous[@]}"; do
    [[ -n "${item}" ]] || continue
    in_list "${item}" "${current[@]}" || set_or_reset_env_var "${item}" ""
  done
  printf '%s\n' "${current[@]}" >"${CUSTOM_KEYS_FILE}"
}

apply_settings() {
  local value
  set_env_var "${ENV_FILE}" "TYPETYPE_VERSION" "${STACK_VERSION}"
  set_env_var "${ENV_FILE}" "HOST_PORT_WEB" "${WEB_PORT}"
  set_env_var "${ENV_FILE}" "ALLOWED_ORIGINS" "$(dotenv_quote "${ORIGINS}")"
  set_env_var "${ENV_FILE}" "AUTH_ALLOW_INSECURE_COOKIES" "${INSECURE_COOKIES}"

  value="${AUTH_SESSION_TTL_DAYS:-30}"
  [[ "${value}" =~ ^[0-9]+$ ]] || die "AUTH_SESSION_TTL_DAYS must be a number of days, got '${value}'."
  set_env_var "${ENV_FILE}" "AUTH_SESSION_TTL_DAYS" "${value}"
  set_env_var "${ENV_FILE}" "YOUTUBE_OUTBOUND_PROXY_URL" "$(dotenv_quote "${YOUTUBE_OUTBOUND_PROXY_URL:-}")"

  set_env_var "${ENV_FILE}" "DRAGONFLY_MAX_MEMORY" "${CACHE_MEMORY}"
  value="${DRAGONFLY_THREADS:-4}"
  [[ "${value}" =~ ^[0-9]+$ ]] || die "DRAGONFLY_THREADS must be a number, got '${value}'."
  set_env_var "${ENV_FILE}" "DRAGONFLY_THREADS" "${value}"

  if [[ ${RECOMMENDER_ON} -eq 1 ]]; then value="true"; else value="false"; fi
  set_env_var "${ENV_FILE}" "RECOMMENDER_ENABLED" "${value}"
  value="${RECOMMENDER_MEMORY_LIMIT:-2g}"
  [[ "${value}" =~ ^[0-9]+[A-Za-z]*$ ]] || die "RECOMMENDER_MEMORY_LIMIT must look like 2g, got '${value}'."
  set_env_var "${ENV_FILE}" "RECOMMENDER_MEMORY_LIMIT" "${value}"
  set_or_reset_env_var "RECOMMENDER_STREAM_REQUESTS_PER_MINUTE" "${RECOMMENDER_STREAM_REQUESTS_PER_MINUTE:-}"
  set_or_reset_env_var "RECOMMENDER_THREADS" "${RECOMMENDER_THREADS:-}"
  set_or_reset_env_var "RECOMMENDER_DEFAULT_ALGORITHM" "${RECOMMENDER_DEFAULT_ALGORITHM:-}"

  if [[ ${TWITCH_ON} -eq 1 ]]; then value="true"; else value="false"; fi
  set_env_var "${ENV_FILE}" "TWITCH_ENABLED" "${value}"
  set_or_reset_env_var "LIVE_SEGMENT_CACHE" "${LIVE_SEGMENT_CACHE:-}"
  set_or_reset_env_var "LIVE_MEMORY_LIMIT" "${LIVE_MEMORY_LIMIT:-}"

  apply_database_settings
  collect_custom_settings

  # With these, a plain "docker compose" run in the stack folder targets the
  # same stack as the launcher, and the helper commands find their way.
  set_env_var "${ENV_FILE}" "COMPOSE_FILE" "$(compose_file_list)"
  set_env_var "${ENV_FILE}" "COMPOSE_PROJECT_NAME" "${COMPOSE_PROJECT_NAME}"
  set_env_var "${ENV_FILE}" "AIO_BACKUP_DIR" "$(dotenv_quote "${BACKUP_DIR}")"
}

# --- Generated Compose override ---------------------------------------------

volume_block() {
  local name="$1" device="$2"
  printf '  %s:\n    driver: local\n    driver_opts:\n      type: none\n      o: bind\n      device: %s\n' \
    "${name}" "$(yaml_quote "${device}")"
}

container_name_of() {
  printf '%s-%s' "${NAME_PREFIX}" "${CONTAINER_SUFFIX[$1]}"
}

# The services that get a container with the current settings.
active_services() {
  local list=(typetype typetype-server typetype-token typetype-downloader dragonfly garage)
  [[ "${DB_MODE}" == "external" ]] || list+=(postgres)
  [[ ${TWITCH_ON} -eq 0 ]] || list+=(typetype-live)
  [[ ${RECOMMENDER_ON} -eq 0 ]] || list+=(typetype-recommender)
  printf '%s\n' "${list[@]}"
}

# A container name exists only once on a server. When a name the stack needs
# belongs to a container that is not part of it, Docker would refuse the start
# with a message that does not help: stop before, and say what to do.
check_container_names() {
  local service name owner
  while IFS= read -r service; do
    name="$(container_name_of "${service}")"
    owner="$(docker inspect --type container "${name}" \
      --format '{{index .Config.Labels "com.docker.compose.project"}}/{{index .Config.Labels "com.docker.compose.service"}}' 2>/dev/null)" || continue
    [[ "${owner}" != "${COMPOSE_PROJECT_NAME}/${service}" ]] || continue
    die "A container named ${name} already exists on this server and is not part of this TypeType install. Rename or remove it, or give the TypeType containers other names with CONTAINER_PREFIX (\"Container names\" in the Unraid template)."
  done < <(active_services)
}

# Containers of an earlier start that carry another name are recreated by
# Compose under the new one. In the Docker tab that looks like a new install,
# so the log says what is going on.
announce_renames() {
  local name service renamed=0
  while IFS='|' read -r name service; do
    [[ -n "${service}" && -n "${CONTAINER_SUFFIX[${service}]:-}" ]] || continue
    [[ "${name}" == "$(container_name_of "${service}")" ]] || renamed=1
  done < <(docker ps -a --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME}" \
    --format '{{.Names}}|{{.Label "com.docker.compose.service"}}' 2>/dev/null || true)
  [[ ${renamed} -eq 0 ]] ||
    log "The TypeType containers get new names ($(container_name_of typetype), $(container_name_of typetype-server) and so on). They are recreated under them: the data is not touched."
}

# Name, labels and extra environment of one service.
service_details() {
  local service="$1" i printed=0
  printf '    container_name: %s\n' "$(yaml_quote "$(container_name_of "${service}")")"
  printf '    labels:\n      net.unraid.docker.icon: %s\n      io.github.typetype-aio.stack: "true"\n' "$(yaml_quote "${ICON_URL}")"
  [[ "${service}" != "typetype" ]] || printf '      net.unraid.docker.webui: "http://[IP]:[PORT:80]/"\n'
  for i in "${!EXTRA_ENV_SERVICE[@]}"; do
    [[ "${EXTRA_ENV_SERVICE[${i}]}" == "${service}" ]] || continue
    [[ ${printed} -eq 1 ]] || printf '    environment:\n'
    printed=1
    printf '      %s: %s\n' "${EXTRA_ENV_KEY[${i}]}" "$(yaml_quote "${EXTRA_ENV_VALUE[${i}]}")"
  done
}

# The official Compose files are used untouched. This generated file only
# changes what a launcher needs:
#  - the data lives in host folders instead of volumes hidden in Docker;
#  - the diagnostic ports of Server, Token and Garage are not published, so
#    they cannot collide with other containers of the host;
#  - the init job gets its script as its command instead of a host file;
#  - the containers get a short name that says what they are;
#  - the containers show the TypeType icon in the Unraid Docker tab;
#  - the settings the official file does not hand over reach their container;
#  - with an external database, the bundled PostgreSQL is not started;
#  - on Redis, the cache gets the memory cap it has on Dragonfly.
write_aio_compose() {
  ICON_URL="${TYPETYPE_AIO_ICON_URL:-${DEFAULT_ICON_URL}}"
  : >"${AIO_COMPOSE_FILE}"
  chmod 600 "${AIO_COMPOSE_FILE}"
  {
    printf '# Generated by TypeType AIO at every start. Do not edit: use\n'
    printf '# docker-compose.override.yml in this folder for your own changes.\n'
    printf 'services:\n'
    printf '  typetype:\n'
    service_details typetype
    printf '  typetype-server:\n    ports: !reset []\n'
    service_details typetype-server
    printf '  typetype-token:\n    ports: !reset []\n'
    service_details typetype-token
    printf '  typetype-downloader:\n'
    service_details typetype-downloader
    printf '  postgres:\n'
    [[ "${DB_MODE}" != "external" ]] || printf '    profiles: ["bundled-database"]\n'
    service_details postgres
    printf '  dragonfly:\n'
    if [[ ${REDIS_ON} -eq 1 ]]; then
      # The Redis command of TypeType, plus the memory cap that Dragonfly has
      # on its side: when full, the cache forgets its oldest entries.
      printf '    command: ["redis-server", "--save", "", "--appendonly", "no", "--maxmemory", "%s", "--maxmemory-policy", "allkeys-lru"]\n' "${CACHE_MEMORY}"
    fi
    service_details dragonfly
    printf '  garage:\n    ports: !reset []\n'
    service_details garage
    if [[ ${TWITCH_ON} -eq 1 ]]; then
      printf '  typetype-live:\n'
      service_details typetype-live
    fi
    if [[ ${RECOMMENDER_ON} -eq 1 ]]; then
      printf '  typetype-recommender:\n'
      [[ "${DB_MODE}" != "external" ]] ||
        printf '    depends_on: !override\n      dragonfly:\n        condition: service_healthy\n'
      service_details typetype-recommender
    fi
    printf '  typetype-init:\n    volumes: !override\n'
    printf '      - typetype_secrets:/run/typetype-secrets\n'
    printf '      - garage_config:/etc/garage\n'
    if [[ "${DB_MODE}" == "external" ]]; then
      printf '    depends_on: !reset {}\n'
      printf '    environment:\n      PGPORT: "%s"\n      PGCONNECT_TIMEOUT: "10"\n' "${DB_PORT}"
    fi
    printf 'volumes:\n'
    volume_block postgres_data "${HOST_DIR[database]}"
    volume_block typetype_secrets "${HOST_CONFIG_DIR}/data/secrets"
    volume_block garage_config "${HOST_CONFIG_DIR}/data/garage-config"
    volume_block garage_meta "${HOST_CONFIG_DIR}/data/garage-meta"
    volume_block garage_data "${HOST_DIR[downloads]}"
    if [[ ${RECOMMENDER_ON} -eq 1 ]]; then
      volume_block recommender_models "${HOST_DIR[models]}"
    fi
  } >>"${AIO_COMPOSE_FILE}"
}

# Host folder each managed volume has to point at.
expected_volume_device() {
  case "$1" in
    postgres_data) printf '%s' "${HOST_DIR[database]}" ;;
    typetype_secrets) printf '%s' "${HOST_CONFIG_DIR}/data/secrets" ;;
    garage_config) printf '%s' "${HOST_CONFIG_DIR}/data/garage-config" ;;
    garage_meta) printf '%s' "${HOST_CONFIG_DIR}/data/garage-meta" ;;
    garage_data) printf '%s' "${HOST_DIR[downloads]}" ;;
    recommender_models) printf '%s' "${HOST_DIR[models]}" ;;
  esac
}

# A Docker volume keeps the folder it was created with. When the user moves a
# folder, the old volume objects have to go: they are only pointers, removing
# them does not touch the files. A volume that was not created by this
# launcher is never removed.
reconcile_volumes() {
  local name full device type expected stale=() names=(postgres_data typetype_secrets garage_config garage_meta garage_data)
  [[ ${RECOMMENDER_ON} -eq 1 ]] && names+=(recommender_models)
  for name in "${names[@]}"; do
    full="${COMPOSE_PROJECT_NAME}_${name}"
    docker volume inspect "${full}" >/dev/null 2>&1 || continue
    type="$(docker volume inspect "${full}" --format '{{index .Options "type"}}/{{index .Options "o"}}' 2>/dev/null || true)"
    device="$(docker volume inspect "${full}" --format '{{index .Options "device"}}' 2>/dev/null || true)"
    expected="$(expected_volume_device "${name}")"
    if [[ "${type}" != "none/bind" ]]; then
      die "The Docker volume ${full} already exists and was not created by TypeType AIO. It may hold the data of another TypeType install, so it is left alone. Set COMPOSE_PROJECT_NAME to another name, or remove that volume yourself if it is not needed."
    fi
    [[ "${device}" == "${expected}" ]] || stale+=("${full}")
  done
  [[ ${#stale[@]} -gt 0 ]] || return 0
  log "The data folders moved on the host. Recreating the containers to follow them (the files are not touched)."
  compose down --remove-orphans || warn "Could not remove the old containers."
  for full in "${stale[@]}"; do
    docker volume rm "${full}" >/dev/null || die "Could not remove the outdated volume ${full}."
  done
}

# --- Stack operations --------------------------------------------------------

pull_images() {
  local attempt
  is_true "${SKIP_PULL:-false}" && return 0
  for attempt in 1 2 3; do
    # The init profile adds the image of the init job, so that it is not
    # downloaded in the middle of a step that has a time limit.
    if compose --profile init pull --quiet; then
      return 0
    fi
    warn "Could not download the images (attempt ${attempt} of 3)."
    sleep $((attempt * 5))
  done
  warn "Going on with the images already on this server, if any."
}

# With an external database, the bundled PostgreSQL container of an earlier
# start must not stay around. Its files are left where they are.
remove_bundled_database_container() {
  local ids=()
  mapfile -t ids < <(docker ps -aq --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME}" \
    --filter "label=com.docker.compose.service=postgres" 2>/dev/null)
  [[ ${#ids[@]} -gt 0 ]] || return 0
  log "An external database is used: removing the bundled PostgreSQL container (its files are kept)."
  docker rm -f "${ids[@]}" >/dev/null 2>&1 || warn "Could not remove the bundled PostgreSQL container."
}

# Looks at the user's PostgreSQL from inside the TypeType network, and stops
# with a plain explanation when TypeType could not use it.
check_external_database() {
  local script out line state="" version="" createdb="" super="" downloader="" vector="" installed="" detail="" major where
  where="${DB_HOST}:${DB_PORT}"
  # shellcheck disable=SC2016
  script='# '"${DB_CHECK_MARKER}"'
q() { psql -h "$POSTGRES_HOST" -U "$POSTGRES_USER" -d "$POSTGRES_DB" -X -tA -v ON_ERROR_STOP=1 -c "$1" 2>/dev/null; }
if ! pg_isready -h "$POSTGRES_HOST" -t 10 >/dev/null 2>&1; then echo "state unreachable"; exit 0; fi
if ! v="$(q "SHOW server_version_num")"; then
  echo "state refused"
  psql -h "$POSTGRES_HOST" -U "$POSTGRES_USER" -d "$POSTGRES_DB" -X -tAc "SELECT 1" 2>&1 | head -n 3 | sed "s/^/detail /"
  exit 0
fi
echo "state ok"
echo "version $v"
echo "createdb $(q "SELECT (rolcreatedb OR rolsuper) FROM pg_roles WHERE rolname = current_user")"
echo "super $(q "SELECT rolsuper FROM pg_roles WHERE rolname = current_user")"
echo "downloader $(q "SELECT count(*) FROM pg_database WHERE datname = '"'"'typetype_downloader'"'"'")"
echo "vector $(q "SELECT count(*) FROM pg_available_extensions WHERE name = '"'"'vector'"'"'")"
echo "installed $(psql -h "$POSTGRES_HOST" -U "$POSTGRES_USER" -d "'"${RECOMMENDER_DB}"'" -X -tA -c "SELECT count(*) FROM pg_extension WHERE extname = '"'"'vector'"'"'" 2>/dev/null || echo 0)"
'
  out="$(timeout 120 "${COMPOSE_CMD[@]}" run --rm -T typetype-init /bin/sh -c "${script}" </dev/null 2>/dev/null || true)"
  while IFS= read -r line; do
    case "${line}" in
      "state "*) state="${line#state }" ;;
      "version "*) version="${line#version }" ;;
      "createdb "*) createdb="${line#createdb }" ;;
      "super "*) super="${line#super }" ;;
      "downloader "*) downloader="${line#downloader }" ;;
      "vector "*) vector="${line#vector }" ;;
      "installed "*) installed="${line#installed }" ;;
      "detail "*) detail="${detail}${detail:+ / }${line#detail }" ;;
    esac
  done <<<"${out}"

  case "${state}" in
    ok) ;;
    unreachable)
      die "Cannot reach PostgreSQL at ${where} from the TypeType containers. Use the IP address of the server that runs it (not localhost) and the port it publishes, and check that PostgreSQL accepts connections from other machines."
      ;;
    refused)
      die "PostgreSQL at ${where} refused user '${DB_USER}' on database '${DB_NAME}': ${detail:-no detail}. Create that database and that user first, or check the password."
      ;;
    *)
      die "Could not check the PostgreSQL server at ${where}. Run 'docker exec TypeType-AIO tt logs' and try again."
      ;;
  esac

  if [[ "${version}" =~ ^[0-9]+$ ]]; then
    major=$((version / 10000))
    if ((major < 17)); then
      warn "This PostgreSQL is version ${major}. TypeType is made for PostgreSQL 17: an older version may not work."
    elif ((major > 17)); then
      warn "This PostgreSQL is version ${major}, newer than the 17 TypeType is made for. The launcher will not be able to back it up."
    fi
  fi
  if [[ "${downloader}" != "1" && "${createdb}" != "t" ]]; then
    die "TypeType needs a second database named typetype_downloader, and user '${DB_USER}' may not create databases. As a PostgreSQL administrator, run: CREATE DATABASE typetype_downloader OWNER \"${DB_USER}\";"
  fi
  if [[ ${RECOMMENDER_ON} -eq 1 ]]; then
    if [[ "${vector}" != "1" ]]; then
      die "Recommendations need the pgvector extension, which is not installed on the PostgreSQL at ${where}. Install it there, or set Recommendations to false."
    fi
    # pgvector can only be added to a database by a PostgreSQL administrator.
    if [[ "${installed}" != "1" && "${super}" != "t" ]]; then
      die "Recommendations need the vector extension inside a database named ${RECOMMENDER_DB}, and only a PostgreSQL administrator can add it: user '${DB_USER}' is not one. As an administrator, run: CREATE DATABASE ${RECOMMENDER_DB} OWNER \"${DB_USER}\"; then, connected to that database: CREATE EXTENSION vector; Or set Recommendations to false."
    fi
  fi
  log "PostgreSQL at ${where} answers (version ${major:-unknown})."
}

run_init() {
  # The official init job: secrets, Garage configuration, Downloader database.
  # Its script is handed over as the command itself, because the init
  # container cannot see the files of the launcher.
  local script status=0
  script="$(cat "${STACK_DIR}/scripts/initialize-stack.sh")"
  timeout "${INIT_TIMEOUT:-900}" "${COMPOSE_CMD[@]}" run --rm -T typetype-init /bin/sh -c "${script}" </dev/null || status=$?
  if [[ ${status} -ne 0 ]]; then
    compose rm -f -s typetype-init >/dev/null 2>&1 || true
  fi
  return ${status}
}

# Hides what should not end up in a pasted log: the identifier of the Garage
# node and the access key.
mask_garage_output() {
  sed -E 's/[0-9a-f]{64}/<hidden>/g; s/GK[0-9a-f]{24}/GK<hidden>/g; s/\b[0-9a-f]{16}\b/<hidden>/g'
}

bootstrap_garage() {
  local out status=0 bin
  # The official script is run as it is, but it builds its own list of Compose
  # files, in an order that does not suit the launcher's file (with an external
  # database, the stack would not even be valid). So for the time of the
  # script, "docker compose" is a stand-in that drops the script's list and
  # uses the launcher's, the same one as for every other step.
  bin="$(mktemp -d "${TMPDIR:-/tmp}/typetype-aio-bin.XXXXXX")"
  # shellcheck disable=SC2016
  {
    printf '#!/bin/bash\n'
    printf 'if [[ "${1:-}" == "compose" ]]; then\n  shift\n'
    printf '  while [[ $# -gt 1 ]]; do\n    case "$1" in\n'
    printf '      -f | --file | --env-file | --project-directory | -p | --project-name | --profile) shift 2 ;;\n'
    printf '      *) break ;;\n    esac\n  done\n'
    printf '  exec %s "$@"\nfi\n' "$(printf '%q ' "${COMPOSE_CMD[@]}")"
    printf 'exec %s "$@"\n' "$(printf '%q' "$(command -v docker)")"
  } >"${bin}/docker"
  chmod 700 "${bin}/docker"
  out="$(cd "${STACK_DIR}" && env -i "${CLEAN_ENV[@]}" "PATH=${bin}:${PATH}" \
    "COMPOSE_FILE=${STACK_DIR}/docker-compose.yml" \
    bash "${STACK_DIR}/scripts/bootstrap-garage.sh" 2>&1)" || status=$?
  rm -rf "${bin}"
  if [[ ${status} -eq 0 ]]; then
    grep '^\[garage-bootstrap\]' <<<"${out}" | mask_garage_output | sed 's/^/    /' || true
  else
    mask_garage_output <<<"${out}" | sed 's/^/    /'
  fi
  return ${status}
}

backup_database() {
  local label="${1:-manual}" user db file
  user="$(get_env_var "${ENV_FILE}" "POSTGRES_USER")"
  db="$(get_env_var "${ENV_FILE}" "POSTGRES_DB")"
  user="${user:-typetype}"
  db="${db:-typetype}"
  label="${label//[^A-Za-z0-9._-]/_}"
  mkdir -p "${BACKUP_DIR}"
  file="${BACKUP_DIR}/typetype-$(date +%Y%m%d-%H%M%S)-${label}.sql.gz"
  if [[ "${DB_MODE}" == "external" ]]; then
    # The init image carries the PostgreSQL 17 tools and the connection settings.
    # shellcheck disable=SC2016
    compose run --rm -T typetype-init /bin/sh -c \
      'pg_dump -h "$POSTGRES_HOST" -U "$POSTGRES_USER" "$POSTGRES_DB"' </dev/null 2>/dev/null |
      gzip >"${file}.part" || true
  else
    compose up -d --wait --wait-timeout 120 postgres >/dev/null || return 1
    compose exec -T postgres pg_dump -U "${user}" "${db}" </dev/null | gzip >"${file}.part" || true
  fi
  # A real dump is never this small: an empty or cut one is thrown away.
  if [[ "$(gzip -dc "${file}.part" 2>/dev/null | head -c 64 | wc -c)" -ge 16 ]]; then
    mv "${file}.part" "${file}"
    chmod 600 "${file}"
    log "Database saved to ${file}"
  else
    rm -f "${file}.part"
    return 1
  fi
  # Keep the eight most recent backups.
  find "${BACKUP_DIR}" -maxdepth 1 -name 'typetype-*.sql.gz' -printf '%T@ %p\n' 2>/dev/null |
    sort -rn | awk 'NR > 8 { sub(/^[^ ]+ /, ""); print }' | while IFS= read -r file; do rm -f "${file}"; done
}

stack_container_ids() {
  docker ps -q --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME}" 2>/dev/null || true
}

# Asks every TypeType container to stop, all at once. Docker goes on with a
# stop even when the launcher itself is stopped before the end, so the moment
# by which every container will be down is written to a file: a launcher that
# starts right after (an update of this container does exactly that) waits for
# it instead of taking a container that is about to die for a running one.
stop_stack_containers() {
  local grace="${STOP_TIMEOUT:-10}" db_grace="${DATABASE_STOP_TIMEOUT:-30}" id service longest pids=()
  longest=$((grace > db_grace ? grace : db_grace))
  printf '%s\n' "$(($(date +%s) + longest + 5))" >"${STOP_MARKER}" 2>/dev/null || true
  while read -r id service; do
    [[ -n "${id}" ]] || continue
    if [[ "${service}" == "postgres" ]]; then
      # The database gets more time to close its files properly.
      docker stop -t "${db_grace}" "${id}" >/dev/null 2>&1 &
    else
      docker stop -t "${grace}" "${id}" >/dev/null 2>&1 &
    fi
    pids+=($!)
  done < <(docker ps --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME}" \
    --format '{{.ID}} {{.Label "com.docker.compose.service"}}' 2>/dev/null || true)
  [[ ${#pids[@]} -eq 0 ]] || wait "${pids[@]}" || true
}

web_container() {
  compose ps -q typetype 2>/dev/null | head -n 1
}

# Shows the state of every container, and the last lines of the ones that
# failed: stopped with an error, restarting, or unhealthy. A container that
# simply is not started yet has nothing to say.
show_diagnostics() {
  local service state code health
  compose ps -a || true
  while read -r service state code health; do
    [[ -n "${service}" ]] || continue
    if [[ "${state}" == "exited" && "${code}" != "0" ]] || [[ "${state}" == "restarting" || "${state}" == "dead" ]] ||
      [[ "${health}" == "unhealthy" ]]; then
      if [[ "${code}" == "137" ]]; then
        log "${service} was stopped by force (code 137): a stop that was still in progress, or not enough memory."
      fi
      log "Last lines of ${service}:"
      compose logs --no-color --tail 15 "${service}" 2>&1 | sed 's/^/    /' || true
    fi
  done < <(compose ps -a --format '{{.Service}} {{.State}} {{.ExitCode}} {{.Health}}' 2>/dev/null || true)
}

print_access() {
  local ip
  log "${1:-TypeType ${STACK_VERSION} is running.}"
  for ip in "${HOST_IPS[@]}"; do
    log "  Open $(origin_for "${ip}" "${WEB_PORT}")"
  done
  [[ ${#HOST_IPS[@]} -gt 0 ]] || log "  Open http://THE-ADDRESS-OF-THIS-SERVER:${WEB_PORT}"
  log "  The first account you create becomes the administrator."
  log "  Addresses accepted for sign-in: ${ORIGINS}"
}
