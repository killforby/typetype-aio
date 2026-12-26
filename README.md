# TypeType AIO

[TypeType](https://github.com/TypeType-Video/TypeType) in one container, made for Unraid.

> **Unofficial.** This project is not made by the TypeType team and is not affiliated with it. For problems with this image, open an issue here. For problems with TypeType, see the [TypeType documentation](https://typetype-video.github.io/Docs-TypeType/).

TypeType lets you watch YouTube, Twitch, NicoNico and BiliBili from your own server. Accounts, history, playlists and subscriptions stay on it.

## How it works

TypeType is not one program but nine: web app, server, token service, downloader, PostgreSQL, cache and object storage, plus two optional services (Twitch and recommendations). The official install runs each of them in its own container.

TypeType AIO puts them all in one. Nothing is rebuilt: the image is the official TypeType images, copied whole, with a small supervisor that does what the official installer does:

1. it writes the configuration and generates every secret;
2. it starts the database, runs the official init script, then starts the other services in the right order;
3. it prepares the storage used for downloads;
4. it starts again a service that stops by itself;
5. when the image brings another TypeType version, it saves the database first.

You see one container in the Docker tab, one log, one web port. The container does not use the Docker socket and needs no special permission.

Which program runs, with which command and settings, is read at build time from the official files of the TypeType version. A new TypeType release that changes the version of PostgreSQL extensions, Redis, Garage or Dragonfly is followed without a change here.

## Requirements

- An x86-64 server. It is made for Unraid; any Linux host with Docker works.
- About 4 GB of free RAM, plus about 1 GB when recommendations are on.
- 20 GB of free disk space, more if people download long videos. The image itself is several GB.

## Install on Unraid

Search for **TypeType AIO** in the Apps tab.

Until it is listed there, add the template by hand from the Unraid terminal:

```bash
wget -O /boot/config/plugins/dockerMan/templates-user/my-TypeType-AIO.xml \
  https://raw.githubusercontent.com/killforby/typetype-aio/main/templates/typetype-aio.xml
```

Then Docker tab, **Add Container**, and choose **TypeType-AIO** in the Template list.

The defaults are fine for use on a home network. Click **Apply**, then open the log of the container. When it says `TypeType ... is running`, open `http://YOUR-SERVER-IP:8082`, or use the WebUI link of the container. With recommendations, a 550 MB language model is downloaded in the background on the first start.

Create an account: **the first account becomes the administrator.**

## Install on another Docker host

```bash
docker run -d --name TypeType-AIO --restart unless-stopped --shm-size=1g \
  -p 8082:80 \
  -v /srv/typetype-aio:/config \
  -v /srv/typetype-aio/data/postgres:/srv/postgres/var/lib/postgresql/data \
  -v /srv/typetype-aio/backups:/backups \
  -v /srv/typetype-aio/downloads:/downloads \
  -v /srv/typetype-aio/data/recommender-models:/srv/typetype-recommender/models \
  ghcr.io/killforby/typetype-aio:latest
```

`/config` and the database folder are required: the container refuses to start with the bundled database when no folder is mapped for it, because the data would be lost at the next update.

## Moving from version 1

Version 1 created nine containers through the Docker socket. Version 2 keeps its data in the same folders, in the same format: nothing is converted, and you can go back.

1. Stop TypeType-AIO, and wait until the nine TypeType containers are stopped.
2. Remove those nine containers. From the Unraid terminal:
   ```bash
   docker rm -f $(docker ps -aq --filter label=com.docker.compose.project=typetype-aio)
   ```
3. Remove the TypeType-AIO container (Docker tab, Remove). Do not delete its folders.
4. Fetch the new template (the `wget` command above), then **Add Container**, template **TypeType-AIO**. Give the same folders as before, and the same web port. Your other settings are to be filled in again.
5. Click **Apply** and read the log.

A container that still has the settings of version 1 stops at once and prints these steps: it changes nothing.

What is different for you:

- the web port is now a port of the container (`80`) that you publish, instead of the `TYPETYPE_WEB_PORT` setting;
- sign-in works from any address the server is opened at. `TYPETYPE_URL` is only needed behind a reverse proxy;
- `tt logs`, `tt update`, `tt down` and `tt compose` are gone: there is one container, with one log;
- the settings `STACK_ON_EXIT`, `CONTAINER_PREFIX`, `AUTO_DETECT_ORIGINS`, `TYPETYPE_VERSION`, `RECOMMENDER_MEMORY_LIMIT`, `LIVE_MEMORY_LIMIT` and `DATABASE_STOP_TIMEOUT` no longer exist. To cap the memory, cap the container. To run an earlier TypeType, use the image tag of that version;
- a file `stack/docker-compose.override.yml` is no longer read.

## Settings

### Folders

Each folder is yours to place. The defaults keep everything under one appdata folder.

| Path in the container | Default on Unraid | What it holds |
| --- | --- | --- |
| `/config` | `/mnt/user/appdata/typetype-aio` | Settings and keys |
| `/srv/postgres/var/lib/postgresql/data` | `.../typetype-aio/data/postgres` | The bundled PostgreSQL: accounts, history, playlists. A fast disk is best |
| `/backups` | `.../typetype-aio/backups` | Database backups, made before each TypeType update and on request |
| `/downloads` | `.../typetype-aio/downloads` | Working files of the download feature. Temporary, but can be large |
| `/srv/typetype-recommender/models` | `.../typetype-aio/data/recommender-models` | Language model of the recommendations, about 550 MB |

To move a folder later: stop the container, move the files, change the path in the template and start it again.

### Main settings

| Setting | Default | What it does |
| --- | --- | --- |
| Web port (container port `80`) | `8082` | Port of the web interface on the server |
| `TYPETYPE_URL` | empty | Addresses of a reverse proxy, separated by commas. See below |
| `TWITCH_ENABLED` | `true` | Twitch: lives, past broadcasts, clips, chat. About 128 MB of RAM |
| `RECOMMENDER_ENABLED` | `true` | Recommendation service. About 1 GB of RAM, 550 MB model downloaded on first start |
| `CACHE_ENGINE` | `redis` | `redis` or `dragonfly`. See below |
| `DATABASE_MODE` | `bundled` | `bundled`, or `external` to use a PostgreSQL you already run. See below |

### Other settings

| Setting | Default | What it does |
| --- | --- | --- |
| `AUTH_ALLOW_INSECURE_COOKIES` | `auto` | Sign-in over plain HTTP. See below |
| `AUTH_SESSION_TTL_DAYS` | `30` | How long a user stays signed in |
| `DRAGONFLY_MAX_MEMORY` | `2gb` | Memory cap of the cache, whichever software runs it |
| `DRAGONFLY_THREADS` | `4` | Threads of the cache, with Dragonfly only |
| `YOUTUBE_OUTBOUND_PROXY_URL` | empty | Proxy or VPN gateway for the requests sent to YouTube |
| `YOUTUBE_COMMENTS_FALLBACK_PROXY_URL` | empty | Second proxy for comments and searches |
| `YOUTUBE_EGRESS_GLUETUN_URL`, `_API_KEY`, `_SERVERS` | empty | Lets TypeType switch the server of a gluetun VPN when YouTube refuses the current one |
| `SUBSCRIPTION_FEED_MAX_CONCURRENT_FETCHES`, `_FRESHNESS_SECONDS`, `_ACTIVE_WINDOW_SECONDS` | empty | How hard the subscription feeds ask YouTube |
| `OIDC_ISSUER`, `OIDC_CLIENT_ID`, `OIDC_CLIENT_SECRET`, `OIDC_PROVIDER_NAME`, `OIDC_SCOPES`, `OIDC_DISCOVERY_URL` | empty | Sign-in through your own identity provider |
| `RECOMMENDER_THREADS`, `RECOMMENDER_STREAM_REQUESTS_PER_MINUTE`, `RECOMMENDER_DEFAULT_ALGORITHM` | empty | Tuning of the recommendation service |
| `LIVE_SEGMENT_CACHE` | empty | Memory for the video segments of the Twitch service |
| `BACKUP_BEFORE_UPDATE` | `true` | Saves the database before moving to another TypeType version |
| `STOP_TIMEOUT` | `8` | Seconds the services get to stop before they are ended by force. Keep it below the stop delay Docker gives the container (10 seconds unless you changed it) |

An empty setting keeps the value TypeType ships with. The [TypeType configuration page](https://typetype-video.github.io/Docs-TypeType/self-hosting/configuration) explains each of them.

Recommendations have three switches: this setting starts the service, the administrator turns it on in TypeType, and each user turns it on for their own home page.

### Addresses and sign-in

Sign-in works from any address and port the server is opened at: its IP address, its name, a port you chose. There is nothing to configure on a home network.

Behind a reverse proxy, list the public address in `TYPETYPE_URL`, for example `https://typetype.example.com`, and point the proxy at the web port.

Browsers refuse secure cookies over plain HTTP. With `AUTH_ALLOW_INSECURE_COOKIES=auto`, plain HTTP cookies are allowed unless every address in `TYPETYPE_URL` is HTTPS. **If TypeType is reachable from the internet, put it behind HTTPS and set this to `false`.** See [Reverse proxy and HTTPS](https://typetype-video.github.io/Docs-TypeType/self-hosting/reverse-proxy) in the TypeType documentation.

### Cache: Redis or Dragonfly

TypeType supports both. The official install uses Dragonfly on PCs and Redis on ARM computers. This image uses Redis by default, which is lighter, and gives it the same memory cap as Dragonfly: when the cache is full, it forgets its oldest entries. Dragonfly needs 256 MB of memory cap for each of its threads.

Switching between the two only empties the cache. An external Redis is not supported.

### Using a PostgreSQL you already run

Set `DATABASE_MODE` to `external` and fill in:

| Setting | Default | What it is |
| --- | --- | --- |
| `DATABASE_HOST` | empty | IP address or name of the server that runs PostgreSQL. Not `localhost`, which for a container means the container itself |
| `DATABASE_PORT` | `5432` | Port PostgreSQL is published on |
| `DATABASE_NAME` | `typetype` | Main database of TypeType |
| `DATABASE_USER` | `typetype` | User that owns the databases |
| `DATABASE_PASSWORD` | empty | Its password |

The image then starts no PostgreSQL of its own and checks yours before anything else. If something is missing, it stops and says what.

What your PostgreSQL has to offer:

- **Three databases, not one.** Besides the main one, TypeType uses `typetype_downloader` and, with recommendations, `typetype_recommender`. They are created automatically when the user may create databases. Otherwise create them first, owned by that user.
- **The pgvector extension**, for recommendations only. It has to be installed on the server and added to the `typetype_recommender` database, which only a PostgreSQL administrator (superuser) can do. Either the user you give is one, or an administrator runs the commands below once. Without pgvector, set `RECOMMENDER_ENABLED` to `false`.
- **PostgreSQL 17** is what TypeType is made for. The image warns on another version and goes on.
- **One TypeType per PostgreSQL server**: the names of the two extra databases are fixed.

The image checks all of this on every start and, when something is missing, stops and prints the command to run.

To prepare a server by hand, as a PostgreSQL administrator:

```sql
CREATE USER typetype WITH PASSWORD 'choose-one';
CREATE DATABASE typetype OWNER typetype;
CREATE DATABASE typetype_downloader OWNER typetype;
CREATE DATABASE typetype_recommender OWNER typetype;
\c typetype_recommender
CREATE EXTENSION vector;
```

Choose between `bundled` and `external` before the first start: switching later does not move the data. The files of the bundled database are never deleted, and its password is kept, so going back to `bundled` finds it as it was.

Backups work the same in both cases, as long as your PostgreSQL is not newer than 17.

### Any other TypeType setting

Every setting of TypeType can be reached from the settings of this container. On Unraid: **Add another Path, Port, Variable, Label or Device**, type Variable.

| Variable you add | Effect |
| --- | --- |
| `TT_ENV_NAME=value` | Writes `NAME=value` to the `.env` file, for the settings the TypeType documentation tells you to put there |
| `TT_SERVER_NAME=value` | Gives `NAME=value` to the server, for the settings the documentation tells you to set "with a Compose override on typetype-server" |
| `TT_TOKEN_`, `TT_DOWNLOADER_`, `TT_RECOMMENDER_`, `TT_LIVE_`, `TT_WEB_` | The same for the other services |

Removing the variable puts the setting back to its TypeType value. A setting this image manages itself (the ones of the tables above, and the secrets) cannot be replaced this way.

## Where the data is

With the default folders:

```
appdata/typetype-aio/
  backups/                  database backups (.sql.gz)
  data/postgres/            the database: accounts, history, playlists
  data/recommender-models/  language model of the recommendations
  data/secrets/             keys generated on first start
  data/garage-config/       configuration of the download storage
  data/garage-meta/         index of the download storage
  downloads/                download working files
  stack/                    .env and the official files in use
```

Back up the appdata folder, or at least `backups/` and `stack/.env`. These folders hold passwords and keys: do not share them on the network. A backup is a plain SQL dump made by `pg_dump`.

## Updates

Each image holds one TypeType version. A new image is built automatically, at most a day after each TypeType release: it is started for real, with each cache, and published only if TypeType answers.

On Unraid, the Docker tab then shows **update ready** for the container. Apply it, or install the **Auto Update Applications** plugin to have it done for you. On its next start, the container saves the database to the backups folder, then runs the new version. Your data is kept.

The build stops, and nothing is published, when a TypeType release changes something this image would not follow by itself: a new service, a new volume, or another PostgreSQL generation (the database files of version 17 cannot be read by version 18).

The image has its own version number, shown on the first line of its log and by `tt version`. What changed in each version is in [CHANGELOG.md](CHANGELOG.md) and on the [Releases page](https://github.com/killforby/typetype-aio/releases), next to one entry per packaged TypeType version.

To go back to an earlier TypeType, use the image tag of that version, such as `ghcr.io/killforby/typetype-aio:1.24.1`. Read the [rollback page](https://typetype-video.github.io/Docs-TypeType/self-hosting/rollback) of TypeType first: a database that a newer version has already changed may not suit an older one.

## Commands

```bash
docker exec -it TypeType-AIO tt status                    # state of every service
docker exec -it TypeType-AIO tt restart                   # restart every service except the database
docker exec -it TypeType-AIO tt restart typetype-server   # restart one service
docker exec -it TypeType-AIO tt backup                    # save the database now
docker exec -it TypeType-AIO tt version                   # versions of the image and of TypeType
```

The log of the container holds the log of every service: each line starts with the name of its service, such as `[typetype-server]` or `[postgres]`. The cache is named `[dragonfly]` whichever software runs it.

## Remove

Remove the TypeType-AIO container. The data stays in the folders you chose until you delete them.

## Troubleshooting

- **The page loads but sign-in fails behind a reverse proxy.** Add the public address to `TYPETYPE_URL`.
- **Signed out after every reload.** You use plain HTTP with `AUTH_ALLOW_INSECURE_COOKIES=false`. Set it to `auto` or `true`, or use HTTPS.
- **The start fails with "port is already allocated".** Another container uses the web port. Change it in the template.
- **"This container still has the settings of TypeType AIO 1".** See [Moving from version 1](#moving-from-version-1).
- **"The database in this folder was not closed, or is still open".** The containers of version 1 are still there: remove them as in [Moving from version 1](#moving-from-version-1).
- **A service "stopped (code ...). Starting it again".** The supervisor restarts it by itself, with a growing pause. The lines of that service just above say why it stopped. Code 137 usually means the server ran out of memory.
- **"Cannot reach PostgreSQL" with an external database.** From a container, the address has to be the IP of the server and the port PostgreSQL is published on. `localhost`, or the name of another container, does not work.
- **After an update the container still runs the old version on Unraid.** A restart keeps the old image. Apply the update, or edit the container and click Apply.

## What this image changes

The official images, Compose files and scripts are bundled untouched. Around them:

- the services reach each other on `127.0.0.1` instead of a Docker network, and the Twitch service listens on port 8090 because the server already uses 8080;
- one line of the web server configuration is changed so that sign-in works on any address and port;
- the start scripts of PostgreSQL, Redis and Dragonfly are skipped: the supervisor creates the database itself, with the same settings, and starts those programs directly;
- the diagnostic ports of the server, the token service and the storage are not published. Only the web port is;
- on Redis, the cache gets a memory cap;
- a random database password is generated on first start, where the official default is a fixed one.

## For maintainers

- `tools/build.sh [-t IMAGE:TAG] [VERSION]` builds the image for one TypeType version. It reads the official Compose files of that version to find the images, and stops on a change the image would not follow.
- `Dockerfile` copies each official image whole under `/srv`, on top of the token service image.
- `rootfs/usr/local/bin/tt` is the supervisor and its commands, `rootfs/opt/typetype-aio/lib.sh` its functions.
- `tests/smoke.sh IMAGE:TAG` starts the image for real with Redis, then Dragonfly, stops it and starts it again on its data. The workflow runs it before publishing.
- `.github/workflows/build.yml` builds, tests and publishes the image: every day when a new TypeType release exists, on a change of this repository, or by hand. GitHub pauses scheduled workflows of a repository that has seen no activity for 60 days: re-enable it in the Actions tab if that happens.
- `CHANGELOG.md` holds the version of the image (its first version heading) and the text of the matching GitHub release; `tools/changelog.sh` reads and checks it.
- The step-by-step procedure for publishing an update, in French: [MAINTENANCE.md](MAINTENANCE.md).

## Credits and licenses

TypeType is the work of [Priveetee and the TypeType contributors](https://github.com/TypeType-Video). Each component keeps its own license: see the [list of repositories](https://typetype-video.github.io/Docs-TypeType/project/repositories).

Unlike version 1, this image contains the official images it is made of, unchanged: TypeType (MIT), PostgreSQL with pgvector, Redis, Dragonfly, Garage and the Playwright browser of the token service. Each keeps its own license, and its files are under `/srv` in the image with their license notices. The list of the exact images of a build is in `/opt/typetype-aio/build/images.txt`.

`icon.png` is the TypeType web app icon, from [TypeType-Frontend](https://github.com/TypeType-Video/TypeType-Frontend) (MIT).

The scripts of this repository are under the [MIT License](LICENSE).
