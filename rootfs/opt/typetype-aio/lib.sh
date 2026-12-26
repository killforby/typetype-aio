#!/usr/bin/env bash
# TypeType AIO - shared functions.
# Sourced by /usr/local/bin/tt. Unofficial project, not affiliated with TypeType.
#
# One container runs every TypeType service. Each official image is copied
# whole into /srv/<service> when this image is built, and started from there
# with the command, user and environment of its own image and of the official
# Compose files. Nothing of TypeType is rebuilt.
# shellcheck shell=bash

AIO_HOME="${TYPETYPE_AIO_HOME:-/opt/typetype-aio}"
BUILD_DIR="${AIO_HOME}/build"
UPSTREAM_DIR="${BUILD_DIR}/upstream"
META_DIR="${BUILD_DIR}/meta"
SRV_DIR="${TYPETYPE_AIO_SRV_DIR:-/srv}"
CONFIG_DIR="${TYPETYPE_AIO_CONFIG_DIR:-/config}"
STACK_DIR="${CONFIG_DIR}/stack"
DATA_DIR="${CONFIG_DIR}/data"
ENV_FILE="${STACK_DIR}/.env"
CUSTOM_KEYS_FILE="${STACK_DIR}/.aio-custom-keys"
OWNER_MARKER="${STACK_DIR}/.aio-single-container"
RUN_DIR="${TYPETYPE_AIO_RUN_DIR:-/run/typetype-aio}"
STACK_JSON="${RUN_DIR}/stack.json"
STOPPING="${RUN_DIR}/stopping"
COMPOSE_BIN="${TYPETYPE_AIO_COMPOSE_BIN:-docker-compose}"

PG_DATA_DIR="${SRV_DIR}/postgres/var/lib/postgresql/data"
MODELS_DIR="${SRV_DIR}/typetype-recommender/models"
DOWNLOADS_DIR="${TYPETYPE_AIO_DOWNLOADS_DIR:-/downloads}"
BACKUP_DIR="${TYPETYPE_AIO_BACKUPS_DIR:-/backups}"
# shellcheck disable=SC2034
declare -A LOCAL_DIR=([database]="${PG_DATA_DIR}")

# Port of the Twitch service. In its own container it listens on 8080, which
# here belongs to the server.
LIVE_PORT="${TYPETYPE_AIO_LIVE_PORT:-8090}"

# Every name the services call each other by leads back to this container.
SERVICE_NAMES="typetype typetype-server typetype-token typetype-downloader typetype-live typetype-recommender postgres dragonfly garage"

# How each service runs: "chroot" inside the files of its image, or "native"
# for a program that needs nothing but itself (and for the token service,
# whose image is the base of this one).
declare -A SVC_MODE=(
  [postgres]=chroot [dragonfly]=chroot [typetype]=chroot
  [typetype-downloader]=chroot [typetype-recommender]=chroot
  [garage]=native [typetype-server]=native [typetype-live]=native [typetype-token]=native
)
# Images whose start script is skipped (see build_service_cmd), by folder
# under /srv: the user their program runs as.
declare -A SVC_RUN_AS=([postgres]=postgres [redis]=redis [dragonfly]=dfly)
# Port a service answers on once it is ready.
declare -A SVC_PORT=(
  [postgres]=5432 [dragonfly]=6379 [garage]=3900 [typetype-token]=8081 [typetype-downloader]=18093
  [typetype-live]="${LIVE_PORT}" [typetype-server]=8080 [typetype-recommender]=8190 [typetype]=80
)

# Settings of .env that are written on every start. A TT_ENV_ variable cannot
# replace them.
MANAGED_KEYS=(
  TYPETYPE_VERSION ALLOWED_ORIGINS AUTH_ALLOW_INSECURE_COOKIES AUTH_SESSION_TTL_DAYS
  YOUTUBE_OUTBOUND_PROXY_URL DRAGONFLY_MAX_MEMORY DRAGONFLY_THREADS RECOMMENDER_ENABLED
  RECOMMENDER_STREAM_REQUESTS_PER_MINUTE RECOMMENDER_THREADS
  RECOMMENDER_DEFAULT_ALGORITHM TWITCH_ENABLED LIVE_SEGMENT_CACHE
  POSTGRES_DB POSTGRES_USER POSTGRES_PASSWORD POSTGRES_HOST
  DATABASE_URL DATABASE_USER DATABASE_PASSWORD DB_URL DB_USER DB_PASSWORD RECOMMENDER_DATABASE_URL
  DOWNLOADER_S3_ACCESS_KEY DOWNLOADER_S3_SECRET_KEY GARAGE_RPC_SECRET
  YOUTUBE_REMOTE_LOGIN_INTERNAL_TOKEN YOUTUBE_SESSION_ENCRYPTION_KEY BILIBILI_SESSION_ENCRYPTION_KEY
  TYPETYPE_SERVER_HOST TYPETYPE_TOKEN_HOST TYPETYPE_DOWNLOADER_HOST TWITCH_SERVICE_URL
  AIO_DATABASE_MODE AIO_CACHE_ENGINE AIO_BUNDLED_POSTGRES_DB AIO_BUNDLED_POSTGRES_USER AIO_BUNDLED_POSTGRES_PASSWORD
)

# Settings that TypeType Server reads from its own environment and that the
# official Compose file does not hand over: they are passed when set.
SERVER_SETTINGS=(
  OIDC_ISSUER OIDC_CLIENT_ID OIDC_CLIENT_SECRET OIDC_PROVIDER_NAME OIDC_SCOPES OIDC_DISCOVERY_URL
  SUBSCRIPTION_FEED_MAX_CONCURRENT_FETCHES SUBSCRIPTION_FEED_FRESHNESS_SECONDS
  SUBSCRIPTION_FEED_ACTIVE_WINDOW_SECONDS YOUTUBE_EGRESS_GLUETUN_URL YOUTUBE_EGRESS_GLUETUN_API_KEY
  YOUTUBE_EGRESS_GLUETUN_SERVERS YOUTUBE_COMMENTS_FALLBACK_PROXY_URL
)

INSECURE_COOKIES="true"
STACK_VERSION=""
TWITCH_ON=0
RECOMMENDER_ON=0
REDIS_ON=1
CACHE_MEMORY="2gb"
ORIGINS=""
SAME_ORIGIN_OK=0
DB_MODE="bundled"
DB_HOST=""
DB_PORT="5432"
DB_NAME="typetype"
DB_USER="typetype"
DB_PASSWORD=""
RECOMMENDER_DB="typetype_recommender"
# Extra environment for the services, as three parallel lists.
EXTRA_ENV_SERVICE=()
EXTRA_ENV_KEY=()
EXTRA_ENV_VALUE=()
# Filled in by build_service_cmd.
SVC_CMD=()
SVC_CWD="/"

bundled_version() {
  cat "${BUILD_DIR}/VERSION" 2>/dev/null || echo "unknown"
}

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

# Turns "https://tv.example.com/watch/" into "https://tv.example.com".
normalize_origin() {
  local raw="${1,,}"
  raw="${raw//[[:space:]]/}"
  if [[ "${raw}" =~ ^(https?://[^/?#]+) ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  fi
}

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

# Hides what should not end up in a pasted log: the identifier of the Garage
# node and the access key.
mask_garage_output() {
  sed -E 's/[0-9a-f]{64}/<hidden>/g; s/GK[0-9a-f]{24}/GK<hidden>/g; s/\b[0-9a-f]{16}\b/<hidden>/g'
}

# --- Settings ----------------------------------------------------------------

# The server accepts a request when the address in the browser is the one the
# request arrived at, whatever the port (see patch_web_template). Only an
# address that differs from it has to be listed: the case of a reverse proxy
# that does not pass the Host header on.
build_origins() {
  local list=() seen="," item origin user_http=0 user_https=0 raw_items=()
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
  list+=("http://localhost")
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
      if [[ ${user_https} -eq 1 && ${user_http} -eq 0 ]]; then INSECURE_COOKIES="false"; else INSECURE_COOKIES="true"; fi
      ;;
    *)
      if is_true "${AUTH_ALLOW_INSECURE_COOKIES}"; then INSECURE_COOKIES="true"; else INSECURE_COOKIES="false"; fi
      ;;
  esac
}

load_settings() {
  STACK_VERSION="$(bundled_version)"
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

# The settings of the last start, for the commands run with "docker exec".
load_runtime_state() {
  [[ -f "${ENV_FILE}" && -f "${STACK_JSON}" ]] || die "TypeType has not been started yet. Start the container first."
  local value
  STACK_VERSION="$(get_env_var "${ENV_FILE}" "TYPETYPE_VERSION")"
  value="$(get_env_var "${ENV_FILE}" "AIO_DATABASE_MODE")"
  DB_MODE="${value:-bundled}"
  REDIS_ON=1
  [[ "$(get_env_var "${ENV_FILE}" "AIO_CACHE_ENGINE")" != "dragonfly" ]] || REDIS_ON=0
  TWITCH_ON=0
  RECOMMENDER_ON=0
  is_true "$(get_env_var "${ENV_FILE}" "TWITCH_ENABLED")" && TWITCH_ON=1
  is_true "$(get_env_var "${ENV_FILE}" "RECOMMENDER_ENABLED")" && RECOMMENDER_ON=1
  is_mounted "${BACKUP_DIR}" || BACKUP_DIR="${CONFIG_DIR}/backups"
  return 0
}

# --- Folders -----------------------------------------------------------------

# True when a folder of the server (or a volume) is mapped exactly there.
is_mounted() {
  awk -v p="$1" '$5 == p { found = 1 } END { exit !found }' /proc/self/mountinfo 2>/dev/null
}

link_dir() {
  local link="$1" target="$2"
  mkdir -p "${target}" "$(dirname "${link}")"
  if [[ -d "${link}" && ! -L "${link}" ]]; then
    rmdir "${link}" 2>/dev/null || die "${link} is not empty: cannot point it at ${target}."
  fi
  ln -sfn "${target}" "${link}"
}

prepare_dirs() {
  local downloads="${DOWNLOADS_DIR}"
  mkdir -p "${RUN_DIR}" "${STACK_DIR}/scripts" "${DATA_DIR}/secrets"
  find "${RUN_DIR:?}" -maxdepth 1 -type f \( -name '*.pid' -o -name '*.restart' -o -name stopping \) -delete

  # The settings of version 1, which created nine containers through the
  # Docker socket: its folders are at other places inside the container.
  if is_mounted /database || is_mounted /models || [[ -S /var/run/docker.sock ]]; then
    die "This container still has the settings of TypeType AIO 1, which ran TypeType in nine containers. Version 2 runs everything in this one, and needs the new template. Your data is safe and is reused as it is. What to do, in order: 1) remove the nine old containers with: docker rm -f \$(docker ps -aq --filter label=com.docker.compose.project=${COMPOSE_PROJECT_NAME:-typetype-aio}) 2) remove this container (not its folders) 3) install TypeType AIO again from the new template, with the same folders. Details: https://github.com/killforby/typetype-aio#moving-from-version-1"
  fi
  if [[ "${DB_MODE}" == "bundled" ]] && ! is_mounted "${PG_DATA_DIR}" && [[ -z "${TYPETYPE_AIO_ALLOW_UNMAPPED:-}" ]]; then
    die "No folder of the server is mapped to ${PG_DATA_DIR}: the database would be lost at the next update. Map a folder to that path (\"Database\" in the Unraid template)."
  fi
  if ! is_mounted "${BACKUP_DIR}"; then BACKUP_DIR="${CONFIG_DIR}/backups"; fi
  mkdir -p "${BACKUP_DIR}"
  [[ "${BACKUP_DIR}" != "${CONFIG_DIR}/backups" ]] || chmod 700 "${BACKUP_DIR}" 2>/dev/null || true
  # The folder the previous versions used when /downloads was not mapped.
  if ! is_mounted "${downloads}"; then downloads="${DATA_DIR}/garage-data"; fi

  # The paths the official services expect, pointed at the folders of the user.
  link_dir /run/typetype-secrets "${DATA_DIR}/secrets"
  link_dir /etc/garage "${DATA_DIR}/garage-config"
  link_dir /var/lib/garage/meta "${DATA_DIR}/garage-meta"
  link_dir /var/lib/garage/data "${downloads}"

  if [[ ${RECOMMENDER_ON} -eq 1 ]]; then
    is_mounted "${MODELS_DIR}" || warn "No folder is mapped to ${MODELS_DIR}: the language model (550 MB) is downloaded again after each update."
    mkdir -p "${MODELS_DIR}"
  fi
}

# The recommender has to write its model in its folder. A folder that already
# holds files is left as it is.
prepare_models_dir() {
  local owner
  [[ ${RECOMMENDER_ON} -eq 1 && -z "$(ls -A "${MODELS_DIR}" 2>/dev/null)" ]] || return 0
  owner="$(resolve_user "${SRV_DIR}/typetype-recommender" "$(service_user typetype-recommender)")"
  [[ -z "${owner}" ]] || chown "${owner}" "${MODELS_DIR}" 2>/dev/null || true
}

# Some storage refuses device files that are not in the real /dev. A service
# must still be able to throw output away, so /dev/null then becomes a plain
# file that anyone may write to, emptied from time to time by trim_null_files.
null_works() {
  (: >"$1") 2>/dev/null
}

ensure_null() {
  local node="$1/dev/null"
  if [[ -c "${node}" ]] && null_works "${node}"; then return 0; fi
  rm -f "${node:?}"
  : >"${node}" && chmod 666 "${node}" ||
    die "Cannot prepare ${node}: the services of this image could not start."
  [[ -n "${NULL_WARNED:-}" ]] || log "This storage does not accept device files: /dev/null of the bundled services is a plain file."
  NULL_WARNED=1
}

trim_null_files() {
  local node
  for node in "${SRV_DIR}"/*/dev/null; do
    [[ -f "${node}" && -s "${node}" ]] || continue
    : >"${node}" 2>/dev/null || true
  done
}

# A service that runs inside the files of its image has no /proc. Some
# libraries read the processor description there to pick their fast paths:
# they get a copy, which does not change while the container runs.
copy_cpu_facts() {
  local root="$1" file dir
  [[ -r /proc/cpuinfo ]] || return 0
  mkdir -p "${root}/proc" 2>/dev/null || return 0
  [[ ! -e "${root}/proc/self" ]] || return 0
  cat /proc/cpuinfo >"${root}/proc/cpuinfo" 2>/dev/null || true
  dir="${root}/sys/devices/system/cpu"
  mkdir -p "${dir}" 2>/dev/null || return 0
  for file in possible present online kernel_max; do
    [[ ! -r "/sys/devices/system/cpu/${file}" ]] ||
      cat "/sys/devices/system/cpu/${file}" >"${dir}/${file}" 2>/dev/null || true
  done
}

# Where a program of an image is, seen from outside that image: the name is
# looked up in the PATH of the image, and links are followed inside it.
program_in_root() {
  local root="$1" program="$2" entry dir path="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" target hops=0
  shift 2
  if [[ "${program}" != /* ]]; then
    for entry in "$@"; do [[ "${entry}" != PATH=* ]] || path="${entry#PATH=}"; done
    while IFS= read -r -d ':' dir; do
      [[ -n "${dir}" ]] || continue
      [[ -e "${root}${dir}/${program}" || -L "${root}${dir}/${program}" ]] || continue
      program="${dir}/${program}"
      break
    done <<<"${path}:"
    [[ "${program}" == /* ]] || { printf '%s' "${program}"; return 0; }
  fi
  while [[ -L "${root}${program}" && ${hops} -lt 10 ]]; do
    target="$(readlink "${root}${program}")"
    [[ "${target}" == /* ]] || target="$(dirname "${program}")/${target}"
    program="${target}"
    hops=$((hops + 1))
  done
  printf '%s%s' "${root}" "${program}"
}

# A program started inside the files of an image sees nothing else: it needs
# its own /dev entries, and the network files Docker wrote for this container.
prepare_roots() {
  local numbers root dev names
  names="127.0.0.1 ${SERVICE_NAMES}"
  grep -qF "${names}" /etc/hosts 2>/dev/null || printf '%s\n' "${names}" >>/etc/hosts ||
    die "Cannot write to /etc/hosts: the services could not find each other."
  for root in "${SRV_DIR}"/*/; do
    root="${root%/}"
    [[ -d "${root}/etc" ]] || continue
    cp -f /etc/hosts "${root}/etc/hosts" 2>/dev/null || true
    cp -f /etc/resolv.conf "${root}/etc/resolv.conf" 2>/dev/null || true
    [[ -e "${root}/bin/sh" ]] || continue
    mkdir -p "${root}/dev/shm" "${root}/tmp"
    chmod 1777 "${root}/dev/shm" "${root}/tmp"
    find "${root:?}/dev/shm" -mindepth 1 -delete 2>/dev/null || true
    while read -r dev numbers; do
      if [[ ! -c "${root}/dev/${dev}" ]]; then
        rm -f "${root:?}/dev/${dev}"
        # shellcheck disable=SC2086
        mknod -m 666 "${root}/dev/${dev}" c ${numbers} 2>/dev/null || true
      fi
      chmod 666 "${root}/dev/${dev}" 2>/dev/null || true
    done <<<"null 1 3
zero 1 5
full 1 7
random 1 8
urandom 1 9"
    ensure_null "${root}"
    copy_cpu_facts "${root}"
    # Some programs (the web server) write their log to /dev/stdout by name.
    for dev in stdout stderr; do
      [[ -p "${root}/dev/${dev}" ]] || { rm -f "${root:?}/dev/${dev}" && mkfifo -m 666 "${root}/dev/${dev}"; }
    done
  done
}

# Puts the name of a service in front of each of its lines. A line is written
# in one go, so that the lines of two services never mix.
prefix_lines() {
  local line
  while IFS= read -r line || [[ -n "${line}" ]]; do
    printf '[%s] %s\n' "$1" "${line}"
  done
}

# Copies what a service writes to /dev/stdout and /dev/stderr, opened by
# name, to the log of this container.
forward_logs() {
  local name="$1" root dev
  [[ "${SVC_MODE[${name}]}" == "chroot" ]] || return 0
  root="$(service_root "${name}")"
  for dev in stdout stderr; do
    [[ -p "${root}/dev/${dev}" ]] || continue
    (
      exec 3<>"${root}/dev/${dev}"
      prefix_lines "${name}" <&3
    ) &
  done
}

# Copies the official stack files of this image next to the .env file, where
# the official scripts expect them.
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
  # Files of the launcher this image replaces: they describe containers that
  # no longer exist.
  rm -f "${STACK_DIR:?}/docker-compose.aio.yml" "${STACK_DIR:?}/.aio-stopping"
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

apply_settings() {
  local value key
  set_env_var "${ENV_FILE}" "TYPETYPE_VERSION" "${STACK_VERSION}"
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
  if [[ ${REDIS_ON} -eq 1 ]]; then value="redis"; else value="dragonfly"; fi
  set_env_var "${ENV_FILE}" "AIO_CACHE_ENGINE" "${value}"

  if [[ ${RECOMMENDER_ON} -eq 1 ]]; then value="true"; else value="false"; fi
  set_env_var "${ENV_FILE}" "RECOMMENDER_ENABLED" "${value}"
  set_or_reset_env_var "RECOMMENDER_STREAM_REQUESTS_PER_MINUTE" "${RECOMMENDER_STREAM_REQUESTS_PER_MINUTE:-}"
  set_or_reset_env_var "RECOMMENDER_THREADS" "${RECOMMENDER_THREADS:-}"
  set_or_reset_env_var "RECOMMENDER_DEFAULT_ALGORITHM" "${RECOMMENDER_DEFAULT_ALGORITHM:-}"

  if [[ ${TWITCH_ON} -eq 1 ]]; then value="true"; else value="false"; fi
  set_env_var "${ENV_FILE}" "TWITCH_ENABLED" "${value}"
  set_or_reset_env_var "LIVE_SEGMENT_CACHE" "${LIVE_SEGMENT_CACHE:-}"

  # The web server finds the other services by address, not by name.
  for key in TYPETYPE_SERVER_HOST TYPETYPE_TOKEN_HOST TYPETYPE_DOWNLOADER_HOST; do
    set_env_var "${ENV_FILE}" "${key}" "127.0.0.1"
  done
  set_env_var "${ENV_FILE}" "TWITCH_SERVICE_URL" "http://127.0.0.1:${LIVE_PORT}"
  # Settings of the launcher this image replaces.
  for key in COMPOSE_FILE COMPOSE_PROJECT_NAME AIO_BACKUP_DIR; do
    unset_env_var "${ENV_FILE}" "${key}"
  done

  apply_database_settings
  collect_custom_settings
}

# --- The official stack definition -------------------------------------------

compose_files() {
  local files=(docker-compose.yml)
  # TypeType ships this file to run its cache on Redis instead of Dragonfly.
  [[ ${REDIS_ON} -eq 1 ]] && files+=(docker-compose.arm64.yml)
  [[ ${RECOMMENDER_ON} -eq 1 ]] && files+=(docker-compose.recommender.yml)
  [[ ${TWITCH_ON} -eq 1 ]] && files+=(docker-compose.twitch.yml)
  printf '%s\n' "${files[@]}"
}

# Lets Docker Compose read the official files with the settings of .env, and
# keeps the result. Compose is only used to read: it starts nothing. It runs
# in an empty environment, because a variable of its environment would win
# over .env and the settings of this container carry some of the same names.
render_stack() {
  local args=() file
  while IFS= read -r file; do args+=(-f "${STACK_DIR}/${file}"); done < <(compose_files)
  (umask 077 && env -i "PATH=${PATH}" "HOME=${HOME:-/root}" "${COMPOSE_BIN}" --project-name typetype \
    --project-directory "${STACK_DIR}" --env-file "${ENV_FILE}" "${args[@]}" --profile init \
    config --format json >"${STACK_JSON}.new") || die "Could not read the official stack definition."
  mv "${STACK_JSON}.new" "${STACK_JSON}"
}

active_services() {
  local list=()
  [[ "${DB_MODE}" == "external" ]] || list+=(postgres)
  list+=(dragonfly garage typetype-token typetype-downloader)
  [[ ${TWITCH_ON} -eq 0 ]] || list+=(typetype-live)
  [[ ${RECOMMENDER_ON} -eq 0 ]] || list+=(typetype-recommender)
  list+=(typetype-server typetype)
  printf '%s\n' "${list[@]}"
}

service_root() {
  case "$1" in
    typetype-token) printf '/' ;;
    dragonfly) if [[ ${REDIS_ON} -eq 1 ]]; then printf '%s/redis' "${SRV_DIR}"; else printf '%s/dragonfly' "${SRV_DIR}"; fi ;;
    *) printf '%s/%s' "${SRV_DIR}" "$1" ;;
  esac
}

service_meta() {
  if [[ "$1" == "dragonfly" && ${REDIS_ON} -eq 1 ]]; then
    printf '%s/redis.json' "${META_DIR}"
  else
    printf '%s/%s.json' "${META_DIR}" "$1"
  fi
}

# One value of the official definition of a service.
stack_value() {
  jq -r --arg s "$1" "(.services[\$s] // {}) | $2 // empty" "${STACK_JSON}"
}

service_user() {
  local user
  user="$(stack_value "$1" '.user')"
  [[ -n "${user}" ]] || user="$(jq -r '.User // empty' "$(service_meta "$1")")"
  printf '%s' "${user}"
}

# Turns the user of an image ("name", "uid", "uid:gid", "name:group") into
# "uid:gid", with the account files of that image. Empty for root.
resolve_user() {
  local root="$1" spec="$2" user group uid gid=""
  [[ -n "${spec}" ]] || return 0
  user="${spec%%:*}"
  group=""
  [[ "${spec}" != *:* ]] || group="${spec#*:}"
  if [[ "${user}" =~ ^[0-9]+$ ]]; then
    uid="${user}"
    gid="$(awk -F: -v u="${uid}" '$3 == u { print $4; exit }' "${root}/etc/passwd" 2>/dev/null || true)"
  else
    uid="$(awk -F: -v n="${user}" '$1 == n { print $3; exit }' "${root}/etc/passwd" 2>/dev/null || true)"
    gid="$(awk -F: -v n="${user}" '$1 == n { print $4; exit }' "${root}/etc/passwd" 2>/dev/null || true)"
    [[ -n "${uid}" ]] || die "The image under ${root} has no user named '${user}'."
  fi
  if [[ "${group}" =~ ^[0-9]+$ ]]; then
    gid="${group}"
  elif [[ -n "${group}" ]]; then
    gid="$(awk -F: -v n="${group}" '$1 == n { print $3; exit }' "${root}/etc/group" 2>/dev/null || true)"
    [[ -n "${gid}" ]] || die "The image under ${root} has no group named '${group}'."
  fi
  [[ "${uid}:${gid:-0}" == "0:0" ]] || printf '%s:%s' "${uid}" "${gid:-${uid}}"
}

# What this container changes in the environment of a service.
service_overrides() {
  case "$1" in
    typetype)
      printf 'TYPETYPE_LIVE_HOST=127.0.0.1\0TYPETYPE_LIVE_PORT=%s\0' "${LIVE_PORT}"
      ;;
    typetype-live)
      printf 'LIVE_ADDR=127.0.0.1:%s\0' "${LIVE_PORT}"
      ;;
    garage)
      printf 'GARAGE_CONFIG_FILE=/etc/garage/garage.toml\0'
      ;;
  esac
}

# Builds the command that starts a service, in SVC_CMD, and the folder it
# starts from, in SVC_CWD. The environment is, in this order: the one of the
# image, the one of the official Compose files, the changes of this container,
# and the TT_<SERVICE>_ settings of the user.
build_service_cmd() {
  local name="$1" root mode meta user workdir runs_as i env=() part=() argv=() loader libs
  root="$(service_root "${name}")"
  mode="${SVC_MODE[${name}]}"
  meta="$(service_meta "${name}")"
  [[ -f "${meta}" ]] || die "The image is missing the description of ${name} (${meta})."

  mapfile -d '' -t env < <(jq -j '(.Env // [])[] | ., "\u0000"' "${meta}")
  mapfile -d '' -t part < <(jq -j --arg s "${name}" '(.services[$s].environment // {}) | to_entries[]
    | select(.value != null) | "\(.key)=\(.value | tostring | gsub("\\$\\$"; "$"))", "\u0000"' "${STACK_JSON}")
  env+=("${part[@]}")
  mapfile -d '' -t part < <(service_overrides "${name}")
  env+=("${part[@]}")
  for i in "${!EXTRA_ENV_SERVICE[@]}"; do
    [[ "${EXTRA_ENV_SERVICE[${i}]}" == "${name}" ]] || continue
    env+=("${EXTRA_ENV_KEY[${i}]}=${EXTRA_ENV_VALUE[${i}]}")
  done
  printf '%s\n' "${env[@]}" | grep -q '^PATH=' ||
    env=("PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" "${env[@]}")

  # The command: entrypoint, then arguments, the Compose file winning over the image.
  mapfile -d '' -t argv < <(jq -j --arg s "${name}" --slurpfile m "${meta}" '
    (.services[$s] // {}) as $c | $m[0] as $i
    | (($c.entrypoint // $i.Entrypoint // []) + ($c.command // $i.Cmd // []))[] | ., "\u0000"' "${STACK_JSON}")
  [[ ${#argv[@]} -gt 0 ]] || die "The image of ${name} does not say which program to start."
  runs_as="${SVC_RUN_AS[$(basename "${root}")]:-}"
  if [[ -n "${runs_as}" ]]; then
    # The start script of these images only prepares folders and changes
    # user, with tools that need more than a program has here. The program is
    # started directly, as the user that script would have chosen.
    mapfile -d '' -t argv < <(jq -j --arg s "${name}" --slurpfile m "${meta}" '
      (.services[$s] // {}) as $c | ($c.command // $m[0].Cmd // [])[] | ., "\u0000"' "${STACK_JSON}")
  fi
  if [[ "${name}" == "dragonfly" && ${REDIS_ON} -eq 1 ]]; then
    # The memory cap that Dragonfly has on its side: when full, the cache
    # forgets its oldest entries.
    argv+=(--maxmemory "${CACHE_MEMORY}" --maxmemory-policy allkeys-lru)
  fi

  user="$(resolve_user "${root}" "${runs_as:-$(service_user "${name}")}")"
  workdir="$(stack_value "${name}" '.working_dir')"
  [[ -n "${workdir}" ]] || workdir="$(jq -r '.WorkingDir // empty' "${meta}")"
  SVC_CWD="/"
  SVC_CMD=(env -i "${env[@]}")
  # Dragonfly reads /proc to learn how much memory and how many processors it
  # may use, and stops without it: it runs outside the files of its image,
  # with the libraries of that image.
  [[ "${name}" != "dragonfly" || ${REDIS_ON} -eq 1 ]] || mode="native"
  if [[ "${mode}" == "chroot" ]]; then
    SVC_CMD+=("$(command -v chroot)")
    [[ -z "${user}" ]] || SVC_CMD+=("--userspec=${user}" "--groups=${user#*:}")
    # shellcheck disable=SC2016
    SVC_CMD+=("${root}" /bin/sh -c '[ ! -d "$0" ] || cd "$0"; exec "$@"' "${workdir:-/}" "${argv[@]}")
  else
    if [[ "${root}" != "/" ]]; then
      argv[0]="$(program_in_root "${root}" "${argv[0]}" "${env[@]}")"
      # The loader of the image, not the one of this container: in most images
      # /lib64/ld-linux-x86-64.so.2 is a link that starts at /.
      loader="$(program_in_root "${root}" /lib64/ld-linux-x86-64.so.2)"
      if [[ -f "${loader}" && ! -L "${loader}" && -x "${loader}" ]] && "${loader}" --verify "${argv[0]}" >/dev/null 2>&1; then
        libs="${root}/lib/x86_64-linux-gnu:${root}/usr/lib/x86_64-linux-gnu:${root}/usr/local/lib:${root}/lib:${root}/usr/lib"
        argv=("${loader}" --library-path "${libs}" "${argv[@]}")
      fi
      [[ ! -d "${root}${workdir}" ]] || SVC_CWD="${root}${workdir:-/}"
    else
      [[ -z "${workdir}" || ! -d "${workdir}" ]] || SVC_CWD="${workdir}"
    fi
    [[ -z "${user}" ]] || SVC_CMD+=("$(command -v setpriv)" "--reuid=${user%%:*}" "--regid=${user#*:}" --clear-groups --)
    SVC_CMD+=("${argv[@]}")
  fi
}

# --- Running the services ----------------------------------------------------

service_pid() {
  local pid
  pid="$(cat "${RUN_DIR}/$1.pid" 2>/dev/null || true)"
  [[ "${pid}" =~ ^[0-9]+$ ]] && kill -0 "${pid}" 2>/dev/null && printf '%s' "${pid}"
}

port_open() {
  (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null
}

# A lock file of PostgreSQL that outlived its process stops the next start
# when another program got the same process number in the meantime.
clear_stale_postgres_lock() {
  local lock="${PG_DATA_DIR}/postmaster.pid" pid
  [[ -f "${lock}" ]] || return 0
  pid="$(head -n 1 "${lock}" 2>/dev/null | tr -d '[:space:]')"
  if [[ "${pid}" =~ ^[0-9]+$ && "$(cat "/proc/${pid}/comm" 2>/dev/null || true)" == "postgres" ]]; then
    return 0
  fi
  rm -f "${lock:?}"
}

# Starts a service and keeps it running: when it stops by itself, it is
# started again, after a pause that grows while it keeps failing.
supervise() {
  local name="$1"
  forward_logs "${name}"
  (
    trap '' INT
    delay=2
    while [[ ! -e "${STOPPING}" ]]; do
      [[ "${name}" != "postgres" ]] || clear_stale_postgres_lock
      build_service_cmd "${name}"
      began="$(date +%s)"
      (cd "${SVC_CWD}" && exec setsid "${SVC_CMD[@]}") > >(prefix_lines "${name}") 2>&1 &
      pid=$!
      printf '%s\n' "${pid}" >"${RUN_DIR}/${name}.pid"
      code=0
      wait "${pid}" || code=$?
      rm -f "${RUN_DIR:?}/${name}.pid"
      [[ ! -e "${STOPPING}" ]] || break
      if [[ -e "${RUN_DIR}/${name}.restart" ]]; then
        rm -f "${RUN_DIR:?}/${name}.restart"
        log "${name} restarts."
        continue
      fi
      (($(date +%s) - began < 60)) || delay=2
      warn "${name} stopped (code ${code}). Starting it again in ${delay} seconds."
      sleep "${delay}" &
      wait $! || true
      ((delay >= 60)) || delay=$((delay * 2))
    done
  ) &
}

# Waits until a service answers on its port. Fails when it does not in time,
# or when a stop was requested.
wait_service() {
  local name="$1" timeout="${2:-120}" port="${SVC_PORT[$1]}" deadline
  deadline=$(($(date +%s) + timeout))
  while (($(date +%s) < deadline)); do
    [[ ! -e "${STOPPING}" ]] || return 1
    ! port_open "${port}" || return 0
    sleep 1 &
    wait $! || true
  done
  warn "${name} does not answer on port ${port} after ${timeout} seconds."
  return 1
}

signal_of() {
  local signal
  signal="$(jq -r '.StopSignal // empty' "$(service_meta "$1")" 2>/dev/null || true)"
  signal="${signal#SIG}"
  printf '%s' "${signal:-TERM}"
}

stop_service() {
  local name="$1" pid
  pid="$(service_pid "${name}")" || return 0
  kill -s "$(signal_of "${name}")" "${pid}" 2>/dev/null || true
}

# Asks every service to stop, the database with the others: PostgreSQL closes
# its connections by itself. What is still there after the delay is ended by force.
stop_all() {
  local name pid alive deadline nudge signal grace="${STOP_TIMEOUT:-8}"
  : >"${STOPPING}"
  for name in "${!SVC_MODE[@]}"; do stop_service "${name}"; done
  deadline=$(($(date +%s) + grace))
  nudge=$(($(date +%s) + 3))
  while (($(date +%s) < deadline)); do
    alive=0
    for name in "${!SVC_MODE[@]}"; do
      pid="$(service_pid "${name}")" || continue
      alive=1
      # A service that waits for its visitors to leave, or whose first
      # program does not pass the request on, is asked again, firmly, with
      # everything it started. The database is left to finish its writes.
      if [[ ${nudge} -gt 0 && "${name}" != "postgres" ]] && (($(date +%s) >= nudge)); then
        # The token service does not stop when asked, in the official
        # install either, where Docker ends it by force. It keeps no data.
        if [[ "${name}" == "typetype-token" ]]; then signal=KILL; else signal=TERM; fi
        kill -s "${signal}" -- "-${pid}" 2>/dev/null || true
      fi
    done
    (($(date +%s) < nudge)) || nudge=0
    [[ ${alive} -eq 1 ]] || break
    sleep 0.2
  done
  for name in "${!SVC_MODE[@]}"; do
    pid="$(service_pid "${name}")" || continue
    [[ "${name}" != "postgres" ]] || warn "PostgreSQL did not stop in ${grace} seconds."
    kill -KILL -- "-${pid}" 2>/dev/null || kill -KILL "${pid}" 2>/dev/null || true
  done
}

# --- Database ----------------------------------------------------------------

pg_major() {
  jq -r '(.Env // [])[] | select(startswith("PG_MAJOR=")) | sub("^PG_MAJOR="; "")' "${META_DIR}/postgres.json" 2>/dev/null | head -n 1
}

# Environment of the official init job: where the database is, and as whom.
init_env() {
  local part=()
  mapfile -d '' -t part < <(jq -j '(.services["typetype-init"].environment // {}) | to_entries[]
    | select(.value != null) | "\(.key)=\(.value | tostring | gsub("\\$\\$"; "$"))", "\u0000"' "${STACK_JSON}")
  printf '%s\0' "PATH=${PATH}" "HOME=/root" "${part[@]}"
  [[ "${DB_MODE}" != "external" ]] || printf '%s\0' "PGPORT=${DB_PORT}" "PGCONNECT_TIMEOUT=10"
}

# Runs a command with that environment. psql, pg_dump and pg_isready are the
# ones of the PostgreSQL image (see /usr/local/bin/pg-tool).
with_init_env() {
  local env=()
  mapfile -d '' -t env < <(init_env)
  env -i "${env[@]}" "$@"
}

check_bundled_database() {
  local have want
  [[ -f "${PG_DATA_DIR}/PG_VERSION" ]] || return 0
  have="$(tr -d '[:space:]' <"${PG_DATA_DIR}/PG_VERSION")"
  want="$(pg_major)"
  [[ -z "${want}" || "${have}" == "${want}" ]] ||
    die "The database files were written by PostgreSQL ${have} and this image runs PostgreSQL ${want}, which cannot read them. Go back to the previous image tag: the backups are in the backups folder."
  if [[ -f "${PG_DATA_DIR}/postmaster.pid" && ! -f "${OWNER_MARKER}" ]]; then
    die "The database in this folder was not closed, or is still open: the containers of a previous TypeType install (TypeType-Database and the others) may still be running. Stop and remove them first. If they are gone, delete the file postmaster.pid in the database folder and start again."
  fi
}

# Creates the files of a new database, the way the start script of the
# PostgreSQL image does: the user and the password of .env, and a password
# asked from every address but this container itself.
init_bundled_database() {
  local root="${SRV_DIR}/postgres" owner user password pwfile status=0 env=()
  [[ ! -s "${PG_DATA_DIR}/PG_VERSION" ]] || return 0
  [[ -z "$(ls -A "${PG_DATA_DIR}" 2>/dev/null)" ]] ||
    die "The database folder holds files but no database. Empty it, or map another folder."
  owner="$(resolve_user "${root}" postgres)"
  user="$(get_env_var "${ENV_FILE}" "POSTGRES_USER")"
  password="$(get_env_var "${ENV_FILE}" "POSTGRES_PASSWORD")"
  log "First start: creating the database..."
  chown "${owner}" "${PG_DATA_DIR}" && chmod 700 "${PG_DATA_DIR}" ||
    die "Cannot hand the database folder over to PostgreSQL (user ${owner})."
  pwfile="${root}/tmp/.aio-pw"
  (umask 077 && printf '%s\n' "${password}" >"${pwfile}")
  chown "${owner}" "${pwfile}"
  mapfile -d '' -t env < <(jq -j '(.Env // [])[] | ., "\u0000"' "${META_DIR}/postgres.json")
  env -i "${env[@]}" "$(command -v chroot)" "--userspec=${owner}" "--groups=${owner#*:}" "${root}" \
    initdb --username="${user:-typetype}" --pwfile=/tmp/.aio-pw -D /var/lib/postgresql/data 2>&1 |
    sed -u 's/^/    /' || status=1
  rm -f "${pwfile:?}"
  [[ ${status} -eq 0 && -s "${PG_DATA_DIR}/PG_VERSION" ]] || die "Could not create the database. See the lines above."
  printf '\nhost all all all scram-sha-256\n' >>"${PG_DATA_DIR}/pg_hba.conf"
}

# The start script of the PostgreSQL image also creates the main database.
create_main_database() {
  # shellcheck disable=SC2016
  with_init_env /bin/sh -c 'until pg_isready -q -h 127.0.0.1 -U "$POSTGRES_USER" -d postgres; do sleep 1; done
    [ "$(psql -h 127.0.0.1 -U "$POSTGRES_USER" -d postgres -X -tAc "SELECT 1 FROM pg_database WHERE datname = '"'"'$POSTGRES_DB'"'"'")" = 1 ] ||
    psql -h 127.0.0.1 -U "$POSTGRES_USER" -d postgres -X -q -c "CREATE DATABASE \"$POSTGRES_DB\""' </dev/null
}

# Looks at the user's PostgreSQL, and stops with a plain explanation when
# TypeType could not use it.
check_external_database() {
  local script out line state="" version="" createdb="" super="" downloader="" vector="" installed="" detail="" major where
  where="${DB_HOST}:${DB_PORT}"
  # shellcheck disable=SC2016
  script='q() { psql -h "$POSTGRES_HOST" -U "$POSTGRES_USER" -d "$POSTGRES_DB" -X -tA -v ON_ERROR_STOP=1 -c "$1" 2>/dev/null; }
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
  out="$(with_init_env timeout 120 /bin/sh -c "${script}" </dev/null 2>/dev/null || true)"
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
      die "Cannot reach PostgreSQL at ${where} from this container. Use the IP address of the server that runs it (not localhost) and the port it publishes, and check that PostgreSQL accepts connections from other machines."
      ;;
    refused)
      die "PostgreSQL at ${where} refused user '${DB_USER}' on database '${DB_NAME}': ${detail:-no detail}. Create that database and that user first, or check the password."
      ;;
    *) die "Could not check the PostgreSQL server at ${where}." ;;
  esac

  if [[ "${version}" =~ ^[0-9]+$ ]]; then
    major=$((version / 10000))
    if ((major < 17)); then
      warn "This PostgreSQL is version ${major}. TypeType is made for PostgreSQL 17: an older version may not work."
    elif ((major > 17)); then
      warn "This PostgreSQL is version ${major}, newer than the 17 TypeType is made for. It cannot be backed up from here."
    fi
  fi
  if [[ "${downloader}" != "1" && "${createdb}" != "t" ]]; then
    die "TypeType needs a second database named typetype_downloader, and user '${DB_USER}' may not create databases. As a PostgreSQL administrator, run: CREATE DATABASE typetype_downloader OWNER \"${DB_USER}\";"
  fi
  if [[ ${RECOMMENDER_ON} -eq 1 ]]; then
    if [[ "${vector}" != "1" ]]; then
      die "Recommendations need the pgvector extension, which is not installed on the PostgreSQL at ${where}. Install it there, or set Recommendations to false."
    fi
    if [[ "${installed}" != "1" && "${super}" != "t" ]]; then
      die "Recommendations need the vector extension inside a database named ${RECOMMENDER_DB}, and only a PostgreSQL administrator can add it: user '${DB_USER}' is not one. As an administrator, run: CREATE DATABASE ${RECOMMENDER_DB} OWNER \"${DB_USER}\"; then, connected to that database: CREATE EXTENSION vector; Or set Recommendations to false."
    fi
  fi
  log "PostgreSQL at ${where} answers (version ${major:-unknown})."
}

# The official init job: secrets, Garage configuration, Downloader database.
run_init() {
  with_init_env /bin/sh "${STACK_DIR}/scripts/initialize-stack.sh" </dev/null 2>&1 | sed -u 's/^/    /'
  return "${PIPESTATUS[0]}"
}

# Text is sorted by the rules of the system PostgreSQL runs on. When those
# rules change (the image moved to a newer system), the indexes built with the
# old ones have to be rebuilt, or a search can miss rows.
refresh_collations() {
  local db list=() failed
  [[ "${DB_MODE}" == "bundled" ]] || return 0
  # shellcheck disable=SC2016
  mapfile -t list < <(with_init_env /bin/sh -c 'psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -X -tA -c \
    "SELECT datname FROM pg_database WHERE datallowconn AND datcollversion IS NOT NULL AND datcollversion <> pg_database_collation_actual_version(oid)"' 2>/dev/null || true)
  for db in "${list[@]}"; do
    [[ "${db}" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || continue
    log "The sorting rules of the system changed: rebuilding the indexes of database ${db}..."
    failed=0
    # shellcheck disable=SC2016
    with_init_env /bin/sh -c 'psql -h 127.0.0.1 -U "$POSTGRES_USER" -d "$0" -X -q -v ON_ERROR_STOP=1 \
      -c "REINDEX DATABASE \"$0\"" -c "ALTER DATABASE \"$0\" REFRESH COLLATION VERSION"' "${db}" >/dev/null 2>&1 || failed=1
    [[ ${failed} -eq 0 ]] || warn "Could not rebuild the indexes of ${db}. TypeType still works; PostgreSQL will warn about it in the log."
  done
}

backup_database() {
  local label="${1:-manual}" file
  label="${label//[^A-Za-z0-9._-]/_}"
  mkdir -p "${BACKUP_DIR}"
  file="${BACKUP_DIR}/typetype-$(date +%Y%m%d-%H%M%S)-${label}.sql.gz"
  # shellcheck disable=SC2016
  with_init_env /bin/sh -c 'pg_dump -h "${POSTGRES_HOST:-postgres}" -U "$POSTGRES_USER" "$POSTGRES_DB"' </dev/null 2>/dev/null |
    gzip >"${file}.part" || true
  # A real dump is never this small: an empty or cut one is thrown away.
  if [[ "$(gzip -dc "${file}.part" 2>/dev/null | head -c 64 | wc -c)" -ge 16 ]]; then
    mv "${file}.part" "${file}"
    chmod 600 "${file}"
    log "Database saved to ${file}"
  else
    rm -f "${file:?}.part"
    return 1
  fi
  # Keep the eight most recent backups.
  find "${BACKUP_DIR}" -maxdepth 1 -name 'typetype-*.sql.gz' -printf '%T@ %p\n' 2>/dev/null |
    sort -rn | awk 'NR > 8 { sub(/^[^ ]+ /, ""); print }' | while IFS= read -r file; do rm -f "${file:?}"; done
}

# --- Storage of the downloads ------------------------------------------------

# The official script prepares Garage through "docker compose exec garage".
# Here Garage is a program of this container: for the time of the script,
# "docker" is a stand-in that runs the Garage command directly.
bootstrap_garage() {
  local out status=0 bin
  bin="$(mktemp -d "${TMPDIR:-/tmp}/typetype-aio-bin.XXXXXX")"
  # shellcheck disable=SC2016
  {
    printf '#!/bin/bash\n'
    printf 'while [[ $# -gt 0 && "$1" != "exec" && "$1" != "up" ]]; do shift; done\n'
    printf '[[ "${1:-}" == "exec" ]] || exit 0\n'
    printf 'while [[ $# -gt 0 && "$1" != "/garage" ]]; do shift; done\n'
    printf '[[ $# -gt 0 ]] || exit 64\nshift\n'
    printf 'export GARAGE_CONFIG_FILE=/etc/garage/garage.toml\n'
    printf 'exec %q "$@"\n' "$(service_root garage)/garage"
  } >"${bin}/docker"
  chmod 700 "${bin}/docker"
  out="$(cd "${STACK_DIR}" && env -i "PATH=${bin}:${PATH}" "HOME=/root" \
    "COMPOSE_FILE=${STACK_DIR}/docker-compose.yml" \
    bash "${STACK_DIR}/scripts/bootstrap-garage.sh" 2>&1)" || status=$?
  rm -f "${bin:?}/docker"
  rmdir "${bin}" 2>/dev/null || true
  if [[ ${status} -eq 0 ]]; then
    grep '^\[garage-bootstrap\]' <<<"${out}" | mask_garage_output | sed 's/^/    /' || true
  else
    mask_garage_output <<<"${out}" | sed 's/^/    /'
  fi
  return ${status}
}

# --- Web ---------------------------------------------------------------------

# A service that runs inside the files of its image cannot see the folder of
# the secrets: the files the official definition gives it are copied in.
copy_secrets() {
  local name root target
  while IFS= read -r name; do
    [[ "${SVC_MODE[${name}]}" == "chroot" ]] || continue
    root="$(service_root "${name}")"
    while IFS= read -r target; do
      [[ "${target}" == /* ]] || continue
      mkdir -p "${root}${target}"
      cp -f "${DATA_DIR}/secrets/"* "${root}${target}/" 2>/dev/null || true
    done < <(jq -r --arg s "${name}" '(.services[$s].volumes // [])[] | select(.source == "typetype_secrets") | .target' "${STACK_JSON}")
  done < <(active_services)
}

# The official web server hands the server the name of the site without its
# port, so the server only recognises its own address on port 80. This
# container is reached on another port: the port is passed on too. That is the
# only line of TypeType this image changes; when it cannot, the addresses have
# to be listed in TYPETYPE_URL.
patch_web_template() {
  local template
  template="$(service_root typetype)/etc/nginx/templates/default.conf.template"
  SAME_ORIGIN_OK=0
  [[ -f "${template}" ]] || return 0
  # shellcheck disable=SC2016
  sed -i 's/proxy_set_header Host \$host;/proxy_set_header Host $http_host;/' "${template}"
  # shellcheck disable=SC2016
  ! grep -q 'proxy_set_header Host \$http_host;' "${template}" || SAME_ORIGIN_OK=1
}

web_answers() {
  curl --noproxy '*' -fsS --max-time 10 -o /dev/null "http://127.0.0.1:${SVC_PORT[typetype]}$1" 2>/dev/null
}
