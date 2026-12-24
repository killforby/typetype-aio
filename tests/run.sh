#!/usr/bin/env bash
# Tests of the launcher. Docker itself is replaced by tests/fake-bin/docker,
# but every generated stack definition is checked by the real "docker compose
# config", against the real TypeType files.
#
#   tests/run.sh /path/to/a/checkout/of/TypeType
#
# The GitHub workflow runs this against the TypeType version it is about to
# package: when an upstream change does not fit the launcher any more, the
# build stops here instead of publishing an image that cannot start.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UPSTREAM_SRC="${1:-${UPSTREAM_SRC:-}}"
[[ -n "${UPSTREAM_SRC}" && -f "${UPSTREAM_SRC}/docker-compose.yml" ]] || {
  echo "usage: tests/run.sh /path/to/TypeType" >&2
  exit 2
}
REAL_DOCKER="$(command -v docker)"
export REAL_DOCKER
WORK="$(mktemp -d)"
if [[ -n "${KEEP_WORK:-}" ]]; then
  echo "work folder kept: ${WORK}" >&2
else
  trap 'rm -rf "${WORK}"' EXIT
fi

PASSED=0
FAILED=0
CASE=""

pass() { PASSED=$((PASSED + 1)); }
fail() {
  FAILED=$((FAILED + 1))
  echo "  FAIL [${CASE}] $*" >&2
}
check() {
  local description="$1"
  shift
  if "$@" >/dev/null 2>&1; then pass; else fail "${description}"; fi
}
check_not() {
  local description="$1"
  shift
  if "$@" >/dev/null 2>&1; then fail "${description}"; else pass; fi
}
env_of() { grep "^$2=" "$1/config/stack/.env" | tail -n 1 | cut -d= -f2-; }

# Creates a fresh world for one test case and prints its folder.
new_case() {
  local dir="${WORK}/$1"
  mkdir -p "${dir}/home/upstream/scripts" "${dir}/config" "${dir}/downloads" "${dir}/fake"
  cp "${ROOT}/rootfs/opt/typetype-aio/lib.sh" "${dir}/home/"
  cp "${UPSTREAM_SRC}/docker-compose.yml" "${UPSTREAM_SRC}/docker-compose.arm64.yml" \
    "${UPSTREAM_SRC}/docker-compose.recommender.yml" \
    "${UPSTREAM_SRC}/docker-compose.twitch.yml" "${UPSTREAM_SRC}/.env.example" "${dir}/home/upstream/"
  cp "${UPSTREAM_SRC}/scripts/initialize-stack.sh" "${UPSTREAM_SRC}/scripts/bootstrap-garage.sh" \
    "${UPSTREAM_SRC}/scripts/bootstrap-env.sh" "${dir}/home/upstream/scripts/"
  echo "1.2.3" >"${dir}/home/upstream/VERSION"
  printf '%s=%s\n%s=%s\n' "${dir}/config" "/mnt/user/appdata/typetype-aio" \
    "${dir}/downloads" "/mnt/user/media/typetype" >"${dir}/fake/mounts"
  printf 'name Tower\naddr br0 192.168.1.50\naddr docker0 172.17.0.1\naddr br-0123456789ab 172.18.0.1\naddr wg0 10.253.0.1\nport free\n' >"${dir}/fake/probe"
  printf 'state ok\nversion 170012\ncreatedb t\nsuper t\ndownloader 0\nvector 1\ninstalled 0\n' >"${dir}/fake/dbprobe"
  : >"${dir}/fake/volumes"
  : >"${dir}/fake/calls.log"
  printf '%s' "${dir}"
}

# Runs "tt COMMAND" inside a test case, with extra environment given as K=V.
tt_in() {
  local dir="$1"
  shift
  local extra=()
  while [[ $# -gt 0 && "$1" == *=* ]]; do
    extra+=("$1")
    shift
  done
  ${TT_EXEC:-} env -i PATH="${ROOT}/tests/fake-bin:${PATH}" HOME="${dir}" \
    FAKE_DIR="${dir}/fake" FAKE_SELF="$(cat /etc/hostname)" REAL_DOCKER="${REAL_DOCKER}" \
    TYPETYPE_AIO_HOME="${dir}/home" TYPETYPE_AIO_CONFIG_DIR="${dir}/config" \
    TYPETYPE_AIO_DOWNLOADS_DIR="${dir}/downloads" TYPETYPE_AIO_DATABASE_DIR="${dir}/database" \
    TYPETYPE_AIO_BACKUPS_DIR="${dir}/backups" TYPETYPE_AIO_MODELS_DIR="${dir}/models" \
    TYPETYPE_AIO_SKIP_SOCKET_CHECK=1 \
    TYPETYPE_AIO_KEEP_ENV="FAKE_DIR FAKE_SELF REAL_DOCKER FAKE_HEALTH FAKE_UP_FAIL FAKE_PULL_FAIL FAKE_WEB_RUNNING" \
    WATCH_INTERVAL=1 UP_RETRY_DELAY=0 "${extra[@]}" bash "${ROOT}/rootfs/usr/local/bin/tt" "$@"
}

# Starts the launcher, waits for the end of its start sequence, then asks it
# to stop as Docker does. Prints the exit status.
launch() {
  local dir="$1" pid status=0 waited=0
  shift
  # "exec" makes the background job the launcher itself, so that the signal
  # below reaches it and not a wrapper shell.
  (TT_EXEC="exec" tt_in "${dir}" "$@" launch) >"${dir}/out.log" 2>&1 &
  pid=$!
  while kill -0 "${pid}" 2>/dev/null; do
    if grep -qE "is running\.|will be here:" "${dir}/out.log"; then
      sleep 0.3
      kill -TERM "${pid}" 2>/dev/null || true
      break
    fi
    sleep 0.2
    waited=$((waited + 1))
    if [[ ${waited} -gt 300 ]]; then
      kill -KILL "${pid}" 2>/dev/null || true
      break
    fi
  done
  wait "${pid}" || status=$?
  printf '%s' "${status}"
}

# The merged definition, as the real Compose resolves it.
resolved() {
  local dir="$1" files=() file
  IFS=':' read -ra files <<<"$(env_of "${dir}" COMPOSE_FILE)"
  local args=(--project-directory "${dir}/config/stack" --env-file "${dir}/config/stack/.env")
  for file in "${files[@]}"; do args+=(-f "${dir}/config/stack/${file}"); done
  COMPOSE_PROJECT_NAME=typetype-aio "${REAL_DOCKER}" compose "${args[@]}" --profile init config --format json
}

json_check() {
  python3 -c "
import json, sys
def plain(value):
    # docker compose config writes every dollar sign twice.
    if isinstance(value, str):
        return value.replace('\$\$', '\$')
    if isinstance(value, list):
        return [plain(v) for v in value]
    if isinstance(value, dict):
        return {k: plain(v) for k, v in value.items()}
    return value
d = plain(json.load(sys.stdin))
services = d['services']
volumes = d.get('volumes', {})
$1
"
}

# Same, on the definition as the launcher's own Compose call resolved it.
launcher_check() {
  local dir="$1" code="$2"
  json_check "${code}" <"${dir}/fake/launcher-resolved.json"
}

# ---------------------------------------------------------------------------
CASE="first start, Twitch and recommendations on"
dir="$(new_case first)"
status="$(launch "${dir}" TYPETYPE_URL="https://TV.Example.com/watch/ , http://nas.lan:8082")"
check "exits cleanly when asked to stop" test "${status}" = "0"
check "reports the first start" grep -q "First start" "${dir}/out.log"
check "prints the address to open" grep -q "Open http://192.168.1.50:8082" "${dir}/out.log"
check "pins the bundled version" test "$(env_of "${dir}" TYPETYPE_VERSION)" = "1.2.3"
check "sets the web port" test "$(env_of "${dir}" HOST_PORT_WEB)" = "8082"
origins="$(env_of "${dir}" ALLOWED_ORIGINS)"
for origin in https://tv.example.com http://nas.lan:8082 http://localhost:8082 http://127.0.0.1:8082 \
  http://192.168.1.50:8082 http://10.253.0.1:8082 http://tower:8082 http://tower.local:8082; do
  check "accepts the origin ${origin}" grep -q ",${origin}," <<<",${origins},"
done
check_not "ignores the Docker bridge addresses" grep -q "172\.1[78]\." <<<"${origins}"
check "allows plain HTTP cookies when an HTTP address is used" test "$(env_of "${dir}" AUTH_ALLOW_INSECURE_COOKIES)" = "true"
check "generates a database password" grep -qE '^POSTGRES_PASSWORD=[0-9a-f]{48}$' "${dir}/config/stack/.env"
check "generates the S3 access key" grep -qE '^DOWNLOADER_S3_ACCESS_KEY=GK[0-9a-f]{24}$' "${dir}/config/stack/.env"
check "generates the S3 secret key" grep -qE '^DOWNLOADER_S3_SECRET_KEY=[0-9a-f]{64}$' "${dir}/config/stack/.env"
check "generates the Garage RPC secret" grep -qE '^GARAGE_RPC_SECRET=[0-9a-f]{64}$' "${dir}/config/stack/.env"
check_not "leaves no placeholder secret" grep -qE '^(YOUTUBE_SESSION_ENCRYPTION_KEY|YOUTUBE_REMOTE_LOGIN_INTERNAL_TOKEN|BILIBILI_SESSION_ENCRYPTION_KEY|GARAGE_RPC_SECRET|DOWNLOADER_S3_[A-Z_]+)=(SET_ME.*)?$' "${dir}/config/stack/.env"
check "turns Twitch on" test "$(env_of "${dir}" TWITCH_ENABLED)" = "true"
check "turns recommendations on" test "$(env_of "${dir}" RECOMMENDER_ENABLED)" = "true"
check "lists the Compose files" test "$(env_of "${dir}" COMPOSE_FILE)" = "docker-compose.yml:docker-compose.arm64.yml:docker-compose.recommender.yml:docker-compose.twitch.yml:docker-compose.aio.yml"
check "keeps the generated Compose file private" test "$(stat -c %a "${dir}/config/stack/docker-compose.aio.yml")" = "600"
check "remembers the password of the bundled database" test "$(env_of "${dir}" AIO_BUNDLED_POSTGRES_PASSWORD)" = "$(env_of "${dir}" POSTGRES_PASSWORD)"
check "runs the cache on Redis by default" launcher_check "${dir}" "
c = services['dragonfly']
assert c['image'].startswith('redis:'), c['image']
assert c['command'] == ['redis-server', '--save', '', '--appendonly', 'no', '--maxmemory', '2gb', '--maxmemory-policy', 'allkeys-lru'], c['command']
"
check "builds on the Redis command TypeType ships" python3 -c "
import sys, yaml
d = yaml.safe_load(open('${UPSTREAM_SRC}/docker-compose.arm64.yml'))
# The launcher repeats this command and adds the memory cap. If TypeType
# changes it, the launcher has to follow.
sys.exit(0 if d['services']['dragonfly']['command'] == ['redis-server', '--save', '', '--appendonly', 'no'] else 1)"
check "hides the Garage identifiers in the log" grep -q "importing access key GK<hidden>" "${dir}/out.log"
check_not "prints no Garage access key" grep -qE "GK[0-9a-f]{24}" "${dir}/out.log"
check_not "prints no Garage node identifier" grep -q "249443009323752e" "${dir}/out.log"
check "keeps .env private" test "$(stat -c %a "${dir}/config/stack/.env")" = "600"
check "gives the official init script to the init job" test "$(cat "${dir}/fake/init-script")" = "$(cat "${UPSTREAM_SRC}/scripts/initialize-stack.sh")"
check "runs the init job with a shell" grep -q " run --rm -T typetype-init /bin/sh -c " "${dir}/fake/calls.log"
check "waits longer with recommendations" grep -q -- "--wait-timeout 900" "${dir}/fake/calls.log"
check "downloads the image of the init job with the others" grep -q -- " --profile init pull --quiet" "${dir}/fake/calls.log"
check "prepares Garage" grep -q "/garage bucket create typetype-downloads" "${dir}/fake/calls.log"
check "imports the Garage key" grep -qE "/garage key import --yes -n typetype-downloader GK[0-9a-f]{24} [0-9a-f]{64}" "${dir}/fake/calls.log"
check "stops the containers on exit" test "$(grep -cE '^stop -t 10 c[13]$' "${dir}/fake/calls.log")" = "2"
check "gives the database more time to stop" grep -q '^stop -t 30 c2$' "${dir}/fake/calls.log"
check "notes until when the stop may last" grep -qE '^[0-9]{10}$' "${dir}/config/stack/.aio-stopping"
order="$(grep -nE ' pull | run --rm -T typetype-init| up -d --remove-orphans|/garage status' "${dir}/fake/calls.log" | cut -d: -f1 | tr '\n' ' ')"
check "runs pull, init, up, Garage in that order" python3 -c "
import sys
n = [int(x) for x in '${order}'.split()]
sys.exit(0 if len(n) >= 4 and n == sorted(n) else 1)"
resolved "${dir}" >"${dir}/resolved.json"
check "publishes only the web port" json_check "
ports = {n: [(p.get('published'), p['target']) for p in s.get('ports', [])] for n, s in services.items()}
assert ports.pop('typetype') == [('8082', 80)], ports
assert all(v == [] for v in ports.values()), ports
" <"${dir}/resolved.json"
check "uses no host file in any container" json_check "
# The Docker daemon cannot see the files of the launcher: a bind mount, an
# env_file, a config, a secret file or a build context would break the start.
assert not d.get('configs') and not d.get('secrets'), (d.get('configs'), d.get('secrets'))
for n, s in services.items():
    assert 'build' not in s and 'env_file' not in s, n
    for v in s.get('volumes', []):
        assert v['type'] == 'volume', (n, v)
" <"${dir}/resolved.json"
check "keeps every volume in the host folders" json_check "
want = {
  'postgres_data': '/mnt/user/appdata/typetype-aio/data/postgres',
  'typetype_secrets': '/mnt/user/appdata/typetype-aio/data/secrets',
  'garage_config': '/mnt/user/appdata/typetype-aio/data/garage-config',
  'garage_meta': '/mnt/user/appdata/typetype-aio/data/garage-meta',
  'garage_data': '/mnt/user/media/typetype',
  'recommender_models': '/mnt/user/appdata/typetype-aio/data/recommender-models',
}
used = {v['source'] for s in services.values() for v in s.get('volumes', [])}
assert used == set(want), used
for name, device in want.items():
    o = volumes[name]['driver_opts']
    assert (o['type'], o['o'], o['device']) == ('none', 'bind', device), (name, o)
" <"${dir}/resolved.json"
check "has the nine services and the init job" json_check "
assert set(services) == {'typetype', 'typetype-server', 'typetype-token', 'typetype-downloader', 'postgres',
  'dragonfly', 'garage', 'typetype-live', 'typetype-recommender', 'typetype-init'}, set(services)
assert d['name'] == 'typetype-aio'
" <"${dir}/resolved.json"
check "pins every TypeType image to the version" json_check "
for n, s in services.items():
    if 'typetype-video' in s['image']:
        assert s['image'].endswith(':1.2.3'), s['image']
" <"${dir}/resolved.json"
check "passes the settings to Server" json_check "
e = services['typetype-server']['environment']
assert e['AUTH_ALLOW_INSECURE_COOKIES'] == 'true'
assert 'http://192.168.1.50:8082' in e['ALLOWED_ORIGINS'].split(',')
assert e['RECOMMENDER_ENABLED'] == 'true'
assert e['TWITCH_SERVICE_URL'].startswith('http://typetype-live')
" <"${dir}/resolved.json"
check "labels the web container for the Unraid Docker tab" json_check "
l = services['typetype']['labels']
assert l['net.unraid.docker.webui'] == 'http://[IP]:[PORT:80]/'
assert l['net.unraid.docker.icon'].endswith('/icon.png')
" <"${dir}/resolved.json"
check "gives each container a short name that says what it is" json_check "
want = {
  'typetype': 'TypeType-Web', 'typetype-server': 'TypeType-Server', 'typetype-token': 'TypeType-Token',
  'typetype-downloader': 'TypeType-Downloader', 'typetype-live': 'TypeType-Twitch',
  'typetype-recommender': 'TypeType-Recs', 'postgres': 'TypeType-Database', 'dragonfly': 'TypeType-Cache',
  'garage': 'TypeType-Storage',
}
got = {n: s.get('container_name') for n, s in services.items()}
# The init job only lives for a few seconds: it keeps the name Compose gives it.
assert got.pop('typetype-init') is None, got
assert got == want, got
# The Unraid dashboard cuts a name from about 20 characters on.
assert all(len(name) <= 19 for name in want.values()), want
" <"${dir}/resolved.json"
check_not "says nothing about new names on a first start" grep -q "get new names" "${dir}/out.log"
for folder in data/postgres data/secrets data/garage-config data/garage-meta data/recommender-models stack backups; do
  check "creates ${folder}" test -d "${dir}/config/${folder}"
done

# ---------------------------------------------------------------------------
CASE="second start"
cp "${dir}/config/stack/.env" "${dir}/env.before"
: >"${dir}/fake/calls.log"
status="$(launch "${dir}" TYPETYPE_URL="https://TV.Example.com/watch/ , http://nas.lan:8082")"
check "exits cleanly" test "${status}" = "0"
check_not "does not report a first start" grep -q "First start" "${dir}/out.log"
check "keeps every secret and setting" cmp -s "${dir}/env.before" "${dir}/config/stack/.env"
check_not "does not back up without a version change" grep -q "pg_dump" "${dir}/fake/calls.log"

# ---------------------------------------------------------------------------
CASE="update to a new version"
touch "${dir}/config/data/postgres/PG_VERSION"
: >"${dir}/fake/calls.log"
status="$(launch "${dir}" TYPETYPE_VERSION=1.2.4)"
check "exits cleanly" test "${status}" = "0"
check "announces the update" grep -q "from 1.2.3 to 1.2.4" "${dir}/out.log"
check "pins the new version" test "$(env_of "${dir}" TYPETYPE_VERSION)" = "1.2.4"
backup="$(find "${dir}/config/backups" -name 'typetype-*-before-1.2.4.sql.gz' | head -n 1)"
check "saves the database first" test -n "${backup}"
check "the backup holds the dump" bash -c "gzip -dc '${backup}' | grep -q 'fake dump'"
check "backs up before the init job" python3 -c "
import sys
lines = open('${dir}/fake/calls.log').read().splitlines()
dump = next(i for i, l in enumerate(lines) if 'pg_dump' in l)
init = next(i for i, l in enumerate(lines) if 'typetype-init' in l)
sys.exit(0 if dump < init else 1)"
check "keeps the database password across the update" test "$(env_of "${dir}" POSTGRES_PASSWORD)" = "$(grep '^POSTGRES_PASSWORD=' "${dir}/env.before" | cut -d= -f2-)"

# ---------------------------------------------------------------------------
CASE="Twitch and recommendations off, HTTPS only"
dir="$(new_case minimal)"
status="$(launch "${dir}" TWITCH_ENABLED=false RECOMMENDER_ENABLED=false CACHE_ENGINE=dragonfly DRAGONFLY_MAX_MEMORY=1gb TYPETYPE_URL=https://tv.example.com TYPETYPE_WEB_PORT=9000)"
check "exits cleanly" test "${status}" = "0"
check "lists only the base files" test "$(env_of "${dir}" COMPOSE_FILE)" = "docker-compose.yml:docker-compose.aio.yml"
check "keeps cookies strict with HTTPS only" test "$(env_of "${dir}" AUTH_ALLOW_INSECURE_COOKIES)" = "false"
check "uses the short wait" grep -q -- "--wait-timeout 180" "${dir}/fake/calls.log"
check_not "creates no model folder" test -d "${dir}/config/data/recommender-models"
resolved "${dir}" >"${dir}/resolved.json"
check "has the seven services and the init job" json_check "
assert set(services) == {'typetype', 'typetype-server', 'typetype-token', 'typetype-downloader', 'postgres',
  'dragonfly', 'garage', 'typetype-init'}, set(services)
assert 'recommender_models' not in volumes
assert services['typetype']['ports'][0]['published'] == '9000'
assert services['postgres']['image'].startswith('postgres:')
assert 'dragonfly' in services['dragonfly']['image'], services['dragonfly']['image']
assert '--maxmemory=1gb' in services['dragonfly']['command'], services['dragonfly']['command']
" <"${dir}/resolved.json"

# ---------------------------------------------------------------------------
CASE="one feature at a time"
for combo in "true false" "false true"; do
  read -r twitch reco <<<"${combo}"
  dir="$(new_case "combo-${twitch}-${reco}")"
  status="$(launch "${dir}" TWITCH_ENABLED="${twitch}" RECOMMENDER_ENABLED="${reco}")"
  check "exits cleanly (twitch=${twitch} reco=${reco})" test "${status}" = "0"
  check "resolves (twitch=${twitch} reco=${reco})" resolved "${dir}"
done

# ---------------------------------------------------------------------------
CASE="awkward values"
dir="$(new_case awkward)"
# shellcheck disable=SC2016
printf '%s=%s\n' "${dir}/config" '/mnt/user/app data/type$type "aio"' >"${dir}/fake/mounts"
# shellcheck disable=SC2016
proxy='http://user:p$ss w#rd@10.0.0.2:8080'
status="$(launch "${dir}" YOUTUBE_OUTBOUND_PROXY_URL="${proxy}" AUTH_ALLOW_INSECURE_COOKIES=false)"
check "exits cleanly" test "${status}" = "0"
check "honours an explicit cookie setting" test "$(env_of "${dir}" AUTH_ALLOW_INSECURE_COOKIES)" = "false"
resolved "${dir}" >"${dir}/resolved.json"
check "keeps a host path with spaces, quotes and a dollar sign" json_check "
assert volumes['postgres_data']['driver_opts']['device'] == '/mnt/user/app data/type\$type \"aio\"/data/postgres'
assert volumes['garage_data']['driver_opts']['device'] == '/mnt/user/app data/type\$type \"aio\"/data/garage-data'
" <"${dir}/resolved.json"
check "falls back to the data folder without a downloads mapping" test -d "${dir}/config/data/garage-data"
PROXY="${proxy}" check "keeps a proxy address with special characters" json_check "
import os
assert services['typetype-server']['environment']['YOUTUBE_OUTBOUND_PROXY_URL'] == os.environ['PROXY']
assert services['typetype-token']['environment']['YOUTUBE_OUTBOUND_PROXY_URL'] == os.environ['PROXY']
" <"${dir}/resolved.json"

# ---------------------------------------------------------------------------
CASE="the appdata folder moved"
dir="$(new_case moved)"
printf 'typetype-aio_postgres_data|none/bind|/mnt/user/old/data/postgres\ntypetype-aio_garage_meta|none/bind|/mnt/user/appdata/typetype-aio/data/garage-meta\n' >"${dir}/fake/volumes"
status="$(launch "${dir}")"
check "exits cleanly" test "${status}" = "0"
check "removes the containers first" grep -q " down --remove-orphans" "${dir}/fake/calls.log"
check "drops the outdated volume" grep -q "^volume rm typetype-aio_postgres_data$" "${dir}/fake/calls.log"
check_not "keeps the volume that still matches" grep -q "^volume rm typetype-aio_garage_meta$" "${dir}/fake/calls.log"

# ---------------------------------------------------------------------------
CASE="a volume of another install"
dir="$(new_case foreign)"
printf 'typetype-aio_postgres_data|/|\n' >"${dir}/fake/volumes"
status="$(launch "${dir}")"
check "refuses to start" test "${status}" = "1"
check "explains why" grep -q "was not created by TypeType AIO" "${dir}/out.log"
check_not "removes nothing" grep -q "^volume rm" "${dir}/fake/calls.log"
check_not "starts nothing" grep -q " up -d" "${dir}/fake/calls.log"

# ---------------------------------------------------------------------------
CASE="no folder mapped"
dir="$(new_case unmapped)"
: >"${dir}/fake/mounts"
status="$(launch "${dir}")"
check "refuses to start" test "${status}" = "1"
check "explains what to map" grep -q "Cannot find the host folder" "${dir}/out.log"

# ---------------------------------------------------------------------------
CASE="services that do not become healthy"
dir="$(new_case unhealthy)"
status="$(launch "${dir}" FAKE_UP_FAIL=1)"
check "stays up and stops cleanly" test "${status}" = "0"
check "says so" grep -q "did not become healthy" "${dir}/out.log"
check "tried the start twice" test "$(grep -c ' up -d --remove-orphans' "${dir}/fake/calls.log")" = "2"
check "shows the container that failed" grep -q "Last lines of typetype-token" "${dir}/out.log"
check "explains a forced stop" grep -q "typetype-token was stopped by force (code 137)" "${dir}/out.log"
check_not "does not pour out the logs of the others" grep -qE "Last lines of (typetype|garage|typetype-server):" "${dir}/out.log"

# ---------------------------------------------------------------------------
CASE="a container that dies during the start"
dir="$(new_case retry)"
touch "${dir}/fake/up-fails-once"
status="$(launch "${dir}")"
check "exits cleanly" test "${status}" = "0"
check "tries again by itself" grep -q "Trying once more" "${dir}/out.log"
check "ends up running" grep -q "is running\." "${dir}/out.log"

# ---------------------------------------------------------------------------
CASE="a start right after a stop"
# Updating the launcher stops it and starts the new one at once, while Docker
# is still stopping the TypeType containers of the old one.
dir="$(new_case afterstop)"
mkdir -p "${dir}/config/stack"
echo "$(($(date +%s) + 3))" >"${dir}/config/stack/.aio-stopping"
touch "${dir}/fake/still-stopping"
began="$(date +%s)"
status="$(launch "${dir}")"
check "exits cleanly" test "${status}" = "0"
check "waits for the stop to finish" grep -q "previous stop is still finishing" "${dir}/out.log"
check "waits before starting anything" python3 -c "
import sys
lines = open('${dir}/out.log').read().split('\n')
wait = next(i for i, l in enumerate(lines) if 'previous stop' in l)
start = next(i for i, l in enumerate(lines) if 'Preparing the secrets' in l)
sys.exit(0 if wait < start else 1)"
check "really waited" test "$(($(date +%s) - began))" -ge 2
rm -f "${dir}/fake/still-stopping"
echo "$(($(date +%s) - 60))" >"${dir}/config/stack/.aio-stopping"
status="$(launch "${dir}")"
check_not "does not wait for a stop that is long over" grep -q "previous stop is still finishing" "${dir}/out.log"
check "still prepares Garage" grep -q "/garage status" "${dir}/fake/calls.log"
check "still says where TypeType will be" grep -q "Open http://192.168.1.50:8082" "${dir}/out.log"

# ---------------------------------------------------------------------------
CASE="found through the name Unraid gives"
dir="$(new_case unraidname)"
status="$(launch "${dir}" FAKE_SELF=TypeType-AIO HOST_CONTAINERNAME=TypeType-AIO HOST_HOSTNAME=Tower)"
check "exits cleanly" test "${status}" = "0"
check "finds its folders" grep -q "configuration and keys: /mnt/user/appdata/typetype-aio" "${dir}/out.log"

# ---------------------------------------------------------------------------
CASE="settings that cannot work"
dir="$(new_case badport)"
status="$(launch "${dir}" TYPETYPE_WEB_PORT=http)"
check "rejects a web port that is not a number" test "${status}" = "1"
dir="$(new_case busyport)"
sed -i 's/^port free$/port busy/' "${dir}/fake/probe"
status="$(launch "${dir}")"
check "warns when the web port is taken" grep -q "already seems to be in use" "${dir}/out.log"

# ---------------------------------------------------------------------------
CASE="helper commands"
dir="$(new_case helpers)"
status="$(launch "${dir}")"
check "status works after a start" tt_in "${dir}" status
check "health passes when the web container is healthy" tt_in "${dir}" health
check_not "health fails when it is not" tt_in "${dir}" FAKE_HEALTH=unhealthy health
check "backup writes a file" tt_in "${dir}" backup
check "the manual backup exists" bash -c "ls '${dir}/config/backups'/typetype-*-manual.sql.gz"
check "down removes the containers" tt_in "${dir}" down
check "version prints" tt_in "${dir}" version
check_not "an unknown command fails" tt_in "${dir}" nonsense
: >"${dir}/fake/calls.log"
status="$(launch "${dir}" STACK_ON_EXIT=keep)"
check_not "STACK_ON_EXIT=keep leaves the containers running" grep -q "^stop " "${dir}/fake/calls.log"

# ---------------------------------------------------------------------------
CASE="the settings of the container stay out of Compose"
# On Unraid every setting of the template is an environment variable of the
# launcher. Compose prefers its own environment to the .env file, so none of
# them may reach it: an empty TYPETYPE_VERSION would mean "latest", and "auto"
# is not a value TypeType Server knows for the cookies.
dir="$(new_case leak)"
status="$(launch "${dir}" TYPETYPE_VERSION= AUTH_ALLOW_INSECURE_COOKIES=auto RECOMMENDER_ENABLED=yes TWITCH_ENABLED=on \
  POSTGRES_PASSWORD=leak ALLOWED_ORIGINS=http://leak HOST_PORT_WEB=1 DATABASE_URL=jdbc:leak DRAGONFLY_URL=redis://leak)"
check "exits cleanly" test "${status}" = "0"
check "gives Compose nothing but what Docker needs" bash -c "! grep -vE '^(PATH|HOME|COMPOSE_PROJECT_NAME|COMPOSE_ANSI|COMPOSE_PROGRESS|COMPOSE_MENU|FAKE_[A-Z_]+|REAL_DOCKER|PWD|SHLVL|_)=' '${dir}/fake/compose-env' | grep -q ."
check "pins the images although TYPETYPE_VERSION is empty" launcher_check "${dir}" "
for n, s in services.items():
    if 'typetype-video' in s['image']:
        assert s['image'].endswith(':1.2.3'), s['image']
"
check "turns auto into a real value for Server" launcher_check "${dir}" "
e = services['typetype-server']['environment']
assert e['AUTH_ALLOW_INSECURE_COOKIES'] == 'true', e['AUTH_ALLOW_INSECURE_COOKIES']
assert e['RECOMMENDER_ENABLED'] == 'true', e['RECOMMENDER_ENABLED']
"
check "lets no stray variable into the stack" launcher_check "${dir}" "
e = services['typetype-server']['environment']
assert 'leak' not in e['ALLOWED_ORIGINS'] and 'leak' not in e['DATABASE_URL'] and 'leak' not in e['DRAGONFLY_URL'], e
assert e['DATABASE_PASSWORD'] != 'leak' and services['postgres']['environment']['POSTGRES_PASSWORD'] != 'leak'
assert services['typetype']['ports'][0]['published'] == '8082'
"

# ---------------------------------------------------------------------------
CASE="folders chosen by the user"
dir="$(new_case folders)"
mkdir -p "${dir}/database" "${dir}/backups" "${dir}/models"
printf '%s=%s\n' "${dir}/database" "/mnt/cache/typetype-db" "${dir}/backups" "/mnt/user/backups/typetype" \
  "${dir}/models" "/mnt/user/ai/typetype" >>"${dir}/fake/mounts"
status="$(launch "${dir}")"
check "exits cleanly" test "${status}" = "0"
check "shows where each folder is" grep -q "database: /mnt/cache/typetype-db" "${dir}/out.log"
check "puts each volume where the user asked" launcher_check "${dir}" "
want = {
  'postgres_data': '/mnt/cache/typetype-db',
  'garage_data': '/mnt/user/media/typetype',
  'recommender_models': '/mnt/user/ai/typetype',
  'typetype_secrets': '/mnt/user/appdata/typetype-aio/data/secrets',
}
for name, device in want.items():
    assert volumes[name]['driver_opts']['device'] == device, (name, volumes[name])
"
check "backup works" tt_in "${dir}" backup
check "writes the backup to the chosen folder" bash -c "ls '${dir}/backups'/typetype-*-manual.sql.gz"
check_not "leaves the default backup folder empty" bash -c "ls '${dir}/config/backups'/typetype-*.sql.gz"

# ---------------------------------------------------------------------------
CASE="a PostgreSQL the user already runs"
dir="$(new_case external)"
# shellcheck disable=SC2016
dbpass='p@ss w$rd#1'
external=(DATABASE_MODE=external DATABASE_HOST=192.168.1.10 DATABASE_PORT=5435 DATABASE_NAME=tt "DATABASE_USER=d@n.de" "DATABASE_PASSWORD=${dbpass}")
status="$(launch "${dir}" "${external[@]}")"
check "exits cleanly" test "${status}" = "0"
check "says which database is used" grep -q "database: your PostgreSQL at 192.168.1.10:5435, database tt" "${dir}/out.log"
check "checks the server before anything else" grep -q "PostgreSQL at 192.168.1.10:5435 answers (version 17)" "${dir}/out.log"
check "checks it before the init job" python3 -c "
import sys
lines = open('${dir}/fake/calls.log').read().split('\n')
probe = next(i for i, l in enumerate(lines) if 'typetype-aio database check' in l)
init = next(i for i, l in enumerate(lines) if 'mkdir -p /run/typetype-secrets' in l)
sys.exit(0 if probe < init else 1)"
check_not "creates no folder for a bundled database" test -d "${dir}/config/data/postgres"
DBPASS="${dbpass}" check "points every service at that server" launcher_check "${dir}" "
import os
pw = os.environ['DBPASS']
e = services['typetype-server']['environment']
assert e['DATABASE_URL'] == 'jdbc:postgresql://192.168.1.10:5435/tt', e['DATABASE_URL']
assert (e['DATABASE_USER'], e['DATABASE_PASSWORD']) == ('d@n.de', pw)
e = services['typetype-downloader']['environment']
assert e['DB_URL'] == 'jdbc:postgresql://192.168.1.10:5435/typetype_downloader', e['DB_URL']
assert (e['DB_USER'], e['DB_PASSWORD']) == ('d@n.de', pw)
e = services['typetype-recommender']['environment']
assert e['RECOMMENDER_DATABASE_URL'] == 'postgresql://d%40n.de:p%40ss%20w%24rd%231@192.168.1.10:5435/typetype_recommender', e['RECOMMENDER_DATABASE_URL']
e = services['typetype-init']['environment']
assert (e['POSTGRES_HOST'], e['PGPORT'], e['PGPASSWORD'], e['POSTGRES_DB']) == ('192.168.1.10', '5435', pw, 'tt'), e
"
check "does not start the bundled PostgreSQL" launcher_check "${dir}" "
assert services['postgres'].get('profiles') == ['bundled-database'], services['postgres'].get('profiles')
assert not [n for n, s in services.items() if 'postgres' in (s.get('depends_on') or {})]
"
# The official Garage script lists the Compose files in its own order. With an
# external database that order gives a stack Docker refuses, so the launcher
# has to make the script use its own list.
check "prepares the download storage with an external database too" grep -q "/garage bucket create typetype-downloads" "${dir}/fake/calls.log"
check_not "never hands Docker a stack it would refuse" grep -q "^invalid:" "${dir}/fake/calls.log"
check_not "reports no trouble with the download storage" grep -q "Could not prepare the storage of downloads" "${dir}/out.log"
check "backup works on that server" tt_in "${dir}" backup
check "the backup holds the dump" bash -c "gzip -dc '${dir}/config/backups'/typetype-*-manual.sql.gz | grep -q 'external database'"

dir="$(new_case external-reasons)"
printf 'state unreachable\n' >"${dir}/fake/dbprobe"
status="$(launch "${dir}" "${external[@]}")"
check "stops when the server cannot be reached" test "${status}" = "1"
check "explains how to reach it" grep -q "Cannot reach PostgreSQL at 192.168.1.10:5435" "${dir}/out.log"
check_not "starts nothing then" grep -q " up -d" "${dir}/fake/calls.log"
printf 'state refused\ndetail psql: error: FATAL:  password authentication failed for user "d@n.de"\n' >"${dir}/fake/dbprobe"
status="$(launch "${dir}" "${external[@]}")"
check "stops on a wrong password" test "${status}" = "1"
check "repeats what PostgreSQL said" grep -q "password authentication failed" "${dir}/out.log"
printf 'state ok\nversion 170012\ncreatedb f\nsuper f\ndownloader 0\nvector 1\ninstalled 0\n' >"${dir}/fake/dbprobe"
status="$(launch "${dir}" "${external[@]}")"
check "stops when the second database cannot be created" test "${status}" = "1"
check "gives the command to create it" grep -q 'CREATE DATABASE typetype_downloader OWNER "d@n.de";' "${dir}/out.log"
printf 'state ok\nversion 170012\ncreatedb f\nsuper f\ndownloader 1\nvector 1\ninstalled 1\n' >"${dir}/fake/dbprobe"
status="$(launch "${dir}" "${external[@]}")"
check "accepts databases created beforehand" test "${status}" = "0"
printf 'state ok\nversion 170012\ncreatedb t\nsuper t\ndownloader 0\nvector 0\ninstalled 0\n' >"${dir}/fake/dbprobe"
status="$(launch "${dir}" "${external[@]}")"
check "stops without pgvector when recommendations are on" test "${status}" = "1"
check "says what to do about pgvector" grep -q "set Recommendations to false" "${dir}/out.log"
status="$(launch "${dir}" "${external[@]}" RECOMMENDER_ENABLED=false)"
check "starts without pgvector when recommendations are off" test "${status}" = "0"
printf 'state ok\nversion 170012\ncreatedb t\nsuper f\ndownloader 0\nvector 1\ninstalled 0\n' >"${dir}/fake/dbprobe"
status="$(launch "${dir}" "${external[@]}")"
check "stops when only an administrator could add pgvector" test "${status}" = "1"
check "gives the commands for the administrator" grep -q 'connected to that database: CREATE EXTENSION vector;' "${dir}/out.log"
status="$(launch "${dir}" "${external[@]}" RECOMMENDER_ENABLED=false)"
check "starts for that user without recommendations" test "${status}" = "0"
printf 'state ok\nversion 160004\ncreatedb t\nsuper t\ndownloader 0\nvector 1\ninstalled 0\n' >"${dir}/fake/dbprobe"
status="$(launch "${dir}" "${external[@]}")"
check "starts on an older PostgreSQL" test "${status}" = "0"
check "warns about the older version" grep -q "This PostgreSQL is version 16" "${dir}/out.log"
status="$(launch "${dir}" DATABASE_MODE=external DATABASE_HOST=localhost DATABASE_PASSWORD=x)"
check "refuses localhost as the address" test "${status}" = "1"
check "explains why" grep -q "means the container itself" "${dir}/out.log"
status="$(launch "${dir}" DATABASE_MODE=external DATABASE_HOST=192.168.1.10)"
check "refuses an external database without a password" test "${status}" = "1"
status="$(launch "${dir}" DATABASE_MODE=cloud)"
check "refuses an unknown database mode" test "${status}" = "1"

# ---------------------------------------------------------------------------
CASE="from the bundled database to an external one and back"
dir="$(new_case roundtrip)"
status="$(launch "${dir}")"
first="$(env_of "${dir}" POSTGRES_PASSWORD)"
touch "${dir}/config/data/postgres/PG_VERSION" "${dir}/fake/bundled-postgres"
: >"${dir}/fake/calls.log"
status="$(launch "${dir}" "${external[@]}")"
check "switches to the external database" test "$(env_of "${dir}" POSTGRES_HOST)" = "192.168.1.10"
check "removes the bundled PostgreSQL container" grep -q "^rm -f pgid$" "${dir}/fake/calls.log"
check "keeps the files of the bundled database" test -e "${dir}/config/data/postgres/PG_VERSION"
status="$(launch "${dir}")"
check "comes back cleanly" test "${status}" = "0"
check "finds the password of the bundled database again" test "$(env_of "${dir}" POSTGRES_PASSWORD)" = "${first}"
check_not "leaves no trace of the external server" grep -qE '^(POSTGRES_HOST|DATABASE_URL|DB_URL|RECOMMENDER_DATABASE_URL)=' "${dir}/config/stack/.env"
check "talks to the bundled PostgreSQL again" launcher_check "${dir}" "
assert services['typetype-server']['environment']['DATABASE_URL'] == 'jdbc:postgresql://postgres:5432/typetype'
assert not services['postgres'].get('profiles')
"

# ---------------------------------------------------------------------------
CASE="a database from before these settings"
dir="$(new_case legacy)"
status="$(launch "${dir}")"
old="$(env_of "${dir}" POSTGRES_PASSWORD)"
sed -i '/^AIO_/d' "${dir}/config/stack/.env"
touch "${dir}/config/data/postgres/PG_VERSION"
status="$(launch "${dir}")"
check "keeps the password an existing database was made with" test "$(env_of "${dir}" POSTGRES_PASSWORD)" = "${old}"
check "records it as the bundled one" test "$(env_of "${dir}" AIO_BUNDLED_POSTGRES_PASSWORD)" = "${old}"

# ---------------------------------------------------------------------------
CASE="TypeType settings passed through"
dir="$(new_case custom)"
# shellcheck disable=SC2016
oidc='s$cret "q" #1'
status="$(launch "${dir}" OIDC_ISSUER=https://id.example.com OIDC_CLIENT_ID=abc "OIDC_CLIENT_SECRET=${oidc}" \
  SUBSCRIPTION_FEED_FRESHNESS_SECONDS=1800 YOUTUBE_EGRESS_GLUETUN_URL=http://192.168.1.2:8000 \
  LIVE_SEGMENT_CACHE=64MiB RECOMMENDER_THREADS=4 \
  TT_ENV_GITHUB_REPO=me/fork TT_SERVER_FOO=bar TT_TOKEN_BAZ=1 TT_LIVE_LIVE_LOG_LEVEL=debug \
  TT_WEB_TYPETYPE_LIVE_PORT=8080 TT_ENV_TYPETYPE_VERSION=9.9.9 "TT_SERVER_BAD-NAME=x")"
check "exits cleanly" test "${status}" = "0"
OIDC="${oidc}" check "gives Server the settings TypeType does not pass on" launcher_check "${dir}" "
import os
e = services['typetype-server']['environment']
assert e['OIDC_ISSUER'] == 'https://id.example.com' and e['OIDC_CLIENT_ID'] == 'abc'
assert e['OIDC_CLIENT_SECRET'] == os.environ['OIDC'], e['OIDC_CLIENT_SECRET']
assert e['SUBSCRIPTION_FEED_FRESHNESS_SECONDS'] == '1800'
assert e['YOUTUBE_EGRESS_GLUETUN_URL'] == 'http://192.168.1.2:8000'
assert 'OIDC_SCOPES' not in e and 'YOUTUBE_EGRESS_GLUETUN_API_KEY' not in e
"
check "applies the prefixed settings to their container" launcher_check "${dir}" "
assert services['typetype-server']['environment']['FOO'] == 'bar'
assert services['typetype-server']['environment']['GITHUB_REPO'] == 'me/fork'
assert services['typetype-token']['environment']['BAZ'] == '1'
assert services['typetype-live']['environment']['LIVE_LOG_LEVEL'] == 'debug'
assert services['typetype']['environment']['TYPETYPE_LIVE_PORT'] == '8080'
assert services['typetype-live']['environment']['LIVE_SEGMENT_CACHE'] == '64MiB'
assert services['typetype-recommender']['environment']['RECOMMENDER_THREADS'] == '4'
"
check "does not let a prefix override the launcher" test "$(env_of "${dir}" TYPETYPE_VERSION)" = "1.2.3"
check "says so" grep -q "TT_ENV_TYPETYPE_VERSION: TYPETYPE_VERSION is set by the launcher" "${dir}/out.log"
status="$(launch "${dir}")"
check "puts a removed setting back to the TypeType value" test "$(env_of "${dir}" GITHUB_REPO)" = "$(grep '^GITHUB_REPO=' "${UPSTREAM_SRC}/.env.example" | cut -d= -f2-)"
check "puts a cleared setting back too" test "$(env_of "${dir}" LIVE_SEGMENT_CACHE)" = "$(grep '^LIVE_SEGMENT_CACHE=' "${UPSTREAM_SRC}/.env.example" | cut -d= -f2-)"
check "drops the removed settings from the containers" launcher_check "${dir}" "
e = services['typetype-server']['environment']
assert 'FOO' not in e and 'OIDC_ISSUER' not in e
assert 'BAZ' not in services['typetype-token']['environment']
"

# ---------------------------------------------------------------------------
CASE="trouble along the way"
dir="$(new_case garagefail)"
touch "${dir}/fake/garage-fails"
status="$(launch "${dir}")"
check "keeps going when the download storage cannot be prepared" test "${status}" = "0"
check "says so" grep -q "Could not prepare the storage of downloads" "${dir}/out.log"
check_not "still hides the Garage identifiers" grep -qE "GK[0-9a-f]{24}|249443009323752e" "${dir}/out.log"
dir="$(new_case initfail)"
touch "${dir}/fake/init-fails"
status="$(launch "${dir}")"
check "stops when the init job fails" test "${status}" = "1"
check_not "starts nothing after a failed init" grep -q " up -d --remove-orphans" "${dir}/fake/calls.log"
dir="$(new_case badcache)"
status="$(launch "${dir}" CACHE_ENGINE=memcached)"
check "refuses an unknown cache" test "${status}" = "1"

# ---------------------------------------------------------------------------
CASE="container names"
# fake/containers lists the containers that already exist: name|project|service.
dir="$(new_case renamed)"
printf '%s\n' 'typetype-aio-typetype-1|typetype-aio|typetype' 'typetype-aio-postgres-1|typetype-aio|postgres' \
  'typetype-aio-typetype-init-run-0123456789ab|typetype-aio|typetype-init' >"${dir}/fake/containers"
status="$(launch "${dir}")"
check "starts over the containers of an earlier launcher" test "${status}" = "0"
check "says that they get new names" grep -q "get new names (TypeType-Web, TypeType-Server and so on)" "${dir}/out.log"
printf '%s\n' 'TypeType-Web|typetype-aio|typetype' 'TypeType-Database|typetype-aio|postgres' \
  'typetype-aio-typetype-init-run-0123456789ab|typetype-aio|typetype-init' >"${dir}/fake/containers"
status="$(launch "${dir}")"
check "starts over its own containers" test "${status}" = "0"
check_not "says nothing once they carry the new names" grep -q "get new names" "${dir}/out.log"

dir="$(new_case nametaken)"
printf '%s\n' 'TypeType-Cache||' >"${dir}/fake/containers"
status="$(launch "${dir}")"
check "refuses to start when a name belongs to another container" test "${status}" = "1"
check "says which name and what to do" grep -q "A container named TypeType-Cache already exists.*CONTAINER_PREFIX" "${dir}/out.log"
check_not "starts nothing then" grep -qE " up -d| run --rm" "${dir}/fake/calls.log"
printf '%s\n' 'TypeType-Web|other-stack|typetype' >"${dir}/fake/containers"
status="$(launch "${dir}")"
check "refuses a name held by another Compose project" test "${status}" = "1"
status="$(launch "${dir}" CONTAINER_PREFIX=Video)"
check "starts with another prefix" test "${status}" = "0"
check "names the containers after that prefix" launcher_check "${dir}" "
got = {s.get('container_name') for n, s in services.items() if n != 'typetype-init'}
assert got == {'Video-Web', 'Video-Server', 'Video-Token', 'Video-Downloader', 'Video-Twitch', 'Video-Recs',
  'Video-Database', 'Video-Cache', 'Video-Storage'}, got
"
printf '%s\n' 'TypeType-Twitch||' 'TypeType-Recs||' 'TypeType-Database||' >"${dir}/fake/containers"
status="$(launch "${dir}" TWITCH_ENABLED=false RECOMMENDER_ENABLED=false "${external[@]}")"
check "ignores the names of the services that are off" test "${status}" = "0"
status="$(launch "${dir}" CONTAINER_PREFIX="my videos")"
check "refuses a prefix Docker would not accept" test "${status}" = "1"
check "explains what a prefix may hold" grep -q "CONTAINER_PREFIX may hold" "${dir}/out.log"
status="$(launch "${dir}" CONTAINER_PREFIX=-tt)"
check "refuses a prefix that starts with a dash" test "${status}" = "1"

# ---------------------------------------------------------------------------
CASE="the Unraid template"
check "is well-formed, with unique names and targets" python3 -c "
import sys
import xml.etree.ElementTree as ET
configs = ET.parse('${ROOT}/templates/typetype-aio.xml').getroot().findall('Config')
names = [c.get('Name') for c in configs]
targets = [c.get('Target') for c in configs]
sys.exit(0 if len(set(names)) == len(names) and len(set(targets)) == len(targets) else 1)"
# A setting shown to the user that the launcher does not read would do nothing.
check "offers only settings the launcher reads" python3 -c "
import re, sys
import xml.etree.ElementTree as ET
code = open('${ROOT}/rootfs/opt/typetype-aio/lib.sh').read() + open('${ROOT}/rootfs/usr/local/bin/tt').read()
unknown = [c.get('Target') for c in ET.parse('${ROOT}/templates/typetype-aio.xml').getroot().findall('Config')
           if c.get('Type') == 'Variable' and not re.search(r'\b' + re.escape(c.get('Target')) + r'\b', code)]
print(unknown)
sys.exit(1 if unknown else 0)"
check "maps only folders the launcher uses" python3 -c "
import sys
import xml.etree.ElementTree as ET
paths = {c.get('Target') for c in ET.parse('${ROOT}/templates/typetype-aio.xml').getroot().findall('Config') if c.get('Type') == 'Path'}
sys.exit(0 if paths == {'/config', '/database', '/backups', '/downloads', '/models', '/var/run/docker.sock'} else 1)"

# ---------------------------------------------------------------------------
# The launcher version and the text of its GitHub release come from CHANGELOG.md.
CASE="changelog"
CHANGELOG_TOOL="${ROOT}/tools/changelog.sh"
changelog_case() {
  printf '%b' "$2" >"${WORK}/changelog-$1.md"
  printf '%s\n' "${WORK}/changelog-$1.md"
}
check "is well formed" "${CHANGELOG_TOOL}" check
check "gives the launcher version" bash -c "'${CHANGELOG_TOOL}' version | grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+'"
check "gives the text of the current version" bash -c "'${CHANGELOG_TOOL}' notes | grep -q '^- '"
check "keeps the next version out of that text" bash -c "! '${CHANGELOG_TOOL}' notes | grep -q '^## '"
GOOD="$(changelog_case good '# C\n\n## [Unreleased]\n- wip\n\n## [1.10.0] - 2027-01-02\n### Fixed\n- ten\n\n## [1.9.3] - 2027-01-01\n- nine\n')"
check "skips the unreleased section" bash -c "[[ \"\$(CHANGELOG_FILE='${GOOD}' '${CHANGELOG_TOOL}' version)\" == 1.10.0 ]]"
check "compares versions as numbers" env "CHANGELOG_FILE=${GOOD}" "${CHANGELOG_TOOL}" check
check "reads one version only" bash -c "[[ \"\$(CHANGELOG_FILE='${GOOD}' '${CHANGELOG_TOOL}' notes 1.9.3)\" == '- nine' ]]"
check_not "accepts a version that is not there" env "CHANGELOG_FILE=${GOOD}" "${CHANGELOG_TOOL}" notes 3.0.0
check_not "accepts a new version below an older one" env \
  "CHANGELOG_FILE=$(changelog_case order '# C\n\n## [1.0.0] - 2026-12-24\n- a\n\n## [1.0.1] - 2026-12-25\n- b\n')" "${CHANGELOG_TOOL}" check
check_not "accepts the same version twice" env \
  "CHANGELOG_FILE=$(changelog_case twice '# C\n\n## [1.0.1] - 2026-12-25\n- b\n\n## [1.0.1] - 2026-12-24\n- a\n')" "${CHANGELOG_TOOL}" check
check_not "accepts a version without a date" env \
  "CHANGELOG_FILE=$(changelog_case nodate '# C\n\n## [1.0.1]\n- a\n')" "${CHANGELOG_TOOL}" check
check_not "accepts a heading that is not a version" env \
  "CHANGELOG_FILE=$(changelog_case heading '# C\n\n## Version 2\n- a\n')" "${CHANGELOG_TOOL}" check
check_not "accepts a version that lists no change" env \
  "CHANGELOG_FILE=$(changelog_case empty '# C\n\n## [1.0.1] - 2026-12-25\n\ntext\n\n## [1.0.0] - 2026-12-24\n- a\n')" "${CHANGELOG_TOOL}" check
check_not "accepts a file without any version" env \
  "CHANGELOG_FILE=$(changelog_case none '# C\n\ntext\n')" "${CHANGELOG_TOOL}" check

# ---------------------------------------------------------------------------
CASE="every case above"
check_not "never handed Docker a stack it would refuse" bash -c "grep -l '^invalid:' '${WORK}'/*/fake/calls.log"

echo
echo "${PASSED} passed, ${FAILED} failed"
[[ ${FAILED} -eq 0 ]]
