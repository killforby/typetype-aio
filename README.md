# TypeType AIO

One container that installs, starts and updates [TypeType](https://github.com/TypeType-Video/TypeType) for you, made for Unraid.

> **Unofficial.** This project is not made by the TypeType team and is not affiliated with it. TypeType itself runs from its official, untouched images. For problems with the launcher, open an issue here. For problems with TypeType, see the [TypeType documentation](https://typetype-video.github.io/Docs-TypeType/).

TypeType lets you watch YouTube, Twitch, NicoNico and BiliBili from your own server. Accounts, history, playlists and subscriptions stay on it.

## How it works

TypeType is not one container but a stack: web app, server, token service, downloader, PostgreSQL, cache and object storage, plus two optional services (Twitch and recommendations). The official way to install it is a script that needs Docker Compose, which Unraid does not have out of the box.

TypeType AIO is a small launcher. You install one container, and it does what the official installer does:

1. it writes the configuration and generates every secret;
2. it downloads the official images of the TypeType version it was built for;
3. it runs the official init job and starts the services in the right order;
4. it prepares the storage used for downloads;
5. when you update the launcher, it saves the database, then updates TypeType.

The TypeType containers show up next to the launcher in the Docker tab, each with a name that says what it is. Leave them alone: the launcher manages them.

| Container | What it is | Name in the `tt` commands |
| --- | --- | --- |
| `TypeType-Web` | The web interface, with the WebUI link | `typetype` |
| `TypeType-Server` | The TypeType server | `typetype-server` |
| `TypeType-Token` | Token service and YouTube sign-in | `typetype-token` |
| `TypeType-Downloader` | Downloads | `typetype-downloader` |
| `TypeType-Twitch` | Twitch, when it is on | `typetype-live` |
| `TypeType-Recs` | Recommendations, when they are on | `typetype-recommender` |
| `TypeType-Database` | The bundled PostgreSQL | `postgres` |
| `TypeType-Cache` | The cache, Redis or Dragonfly | `dragonfly` |
| `TypeType-Storage` | Storage of the downloads (Garage) | `garage` |

A container named `typetype-aio-typetype-init-run-...` also appears for a few seconds at each start: it is the official init job, and it removes itself.

### What it needs: the Docker socket

To create containers, the launcher is given `/var/run/docker.sock`. **That is full control of Docker on the server, which is the same as root access.** The launcher only contains the Docker command line and the scripts in this repository, which you can read in `rootfs/`. Install it only if you are comfortable with that.

## Requirements

- An x86-64 server. It is made for Unraid; any Linux host with Docker works.
- About 4 GB of free RAM for the stack, plus about 1 GB when recommendations are on.
- 20 GB of free disk space, more if people download long videos.

## Install on Unraid

Search for **TypeType AIO** in the Apps tab.

Until it is listed there, add the template by hand from the Unraid terminal:

```bash
wget -O /boot/config/plugins/dockerMan/templates-user/my-TypeType-AIO.xml \
  https://raw.githubusercontent.com/killforby/typetype-aio/main/templates/typetype-aio.xml
```

Then Docker tab, **Add Container**, and choose **TypeType-AIO** in the Template list.

The defaults are fine for use on a home network. Click **Apply**, then open the log of the container: the first start downloads several GB of images, and with recommendations a 550 MB language model, so it can take a while. When the log says `TypeType ... is running`, open the address it prints, `http://YOUR-SERVER-IP:8082`.

Create an account: **the first account becomes the administrator.**

Turn on **Autostart** for TypeType-AIO in the Docker tab: after a reboot, TypeType starts only when the launcher does.

## Install on another Docker host

```bash
docker run -d --name TypeType-AIO --restart unless-stopped \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v /srv/typetype-aio:/config \
  ghcr.io/killforby/typetype-aio:latest
```

Only `/config` is needed: the other folders then live inside it. Map `/database`, `/backups`, `/downloads` or `/models` to put them elsewhere.

## Settings

### Folders

Each folder is yours to place. The defaults keep everything under one appdata folder.

| Folder | Default on Unraid | What it holds |
| --- | --- | --- |
| `/config` | `/mnt/user/appdata/typetype-aio` | Settings, keys, the files TypeType needs to start |
| `/database` | `.../typetype-aio/data/postgres` | The bundled PostgreSQL: accounts, history, playlists. A fast disk is best |
| `/backups` | `.../typetype-aio/backups` | Database backups, made before each update and on request |
| `/downloads` | `.../typetype-aio/downloads` | Working files of the download feature. Temporary, but can be large |
| `/models` | `.../typetype-aio/data/recommender-models` | Language model of the recommendations, about 550 MB |

To move a folder later: stop the launcher, move the files, change the path in the template and start it again. It notices and reconnects the containers to the new place.

### Main settings

| Setting | Default | What it does |
| --- | --- | --- |
| `TYPETYPE_WEB_PORT` | `8082` | Port of the web interface on the server |
| `TYPETYPE_URL` | empty | Other addresses you open TypeType at, separated by commas. See below |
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
| `RECOMMENDER_MEMORY_LIMIT` | `2g` | Memory cap of the recommendation service |
| `RECOMMENDER_THREADS`, `RECOMMENDER_STREAM_REQUESTS_PER_MINUTE`, `RECOMMENDER_DEFAULT_ALGORITHM` | empty | Tuning of the recommendation service |
| `LIVE_SEGMENT_CACHE`, `LIVE_MEMORY_LIMIT` | empty | Memory of the Twitch service |
| `TYPETYPE_VERSION` | empty | Empty runs the version the launcher was built for |
| `STACK_ON_EXIT` | `stop` | What happens to TypeType when the launcher stops: `stop`, `down` or `keep` |
| `BACKUP_BEFORE_UPDATE` | `true` | Saves the database before moving to another TypeType version |
| `STOP_TIMEOUT` | `10` | Seconds a TypeType container gets to stop before Docker ends it by force |
| `DATABASE_STOP_TIMEOUT` | `30` | The same for the bundled PostgreSQL, which gets more time to close its files |
| `AUTO_DETECT_ORIGINS` | `true` | Finds the addresses of the server by itself. See below |
| `CONTAINER_PREFIX` | `TypeType` | First part of the container names. Change it only if a name such as `TypeType-Web` is already used on the server |

An empty setting keeps the value TypeType ships with. The [TypeType configuration page](https://typetype-video.github.io/Docs-TypeType/self-hosting/configuration) explains each of them.

Recommendations have three switches: this setting installs the service, the administrator turns it on in TypeType, and each user turns it on for their own home page.

### Addresses and sign-in

TypeType only accepts sign-in from the addresses it knows. A page can load fine and still answer sign-in with an empty error when the address in your browser is not on the list.

On every start, the launcher looks at the server and accepts its IP addresses, its name and `name.local`, on the web port. That covers a home network with nothing to configure. The log prints the list.

To look at the server, it runs a helper container for a few seconds on the network of the server. Set `AUTO_DETECT_ORIGINS` to `false` to skip that, and list your addresses in `TYPETYPE_URL` instead.

Add anything else to `TYPETYPE_URL`, for example a domain behind a reverse proxy: `https://typetype.example.com`.

Browsers refuse secure cookies over plain HTTP. With `AUTH_ALLOW_INSECURE_COOKIES=auto`, the launcher allows plain HTTP cookies unless every address in `TYPETYPE_URL` is HTTPS. **If TypeType is reachable from the internet, put it behind HTTPS and set this to `false`.** See [Reverse proxy and HTTPS](https://typetype-video.github.io/Docs-TypeType/self-hosting/reverse-proxy) in the TypeType documentation: point your proxy at the web port.

### Cache: Redis or Dragonfly

TypeType supports both. The official install uses Dragonfly on PCs and Redis on ARM computers. The launcher uses Redis by default, which is lighter, and gives it the same memory cap as Dragonfly: when the cache is full, it forgets its oldest entries. The container is named `TypeType-Cache` in both cases.

Switching between the two only empties the cache.

An external Redis is not supported. The TypeType downloader can only reach a cache
by host and port, without a password or a database number, and TypeType keys have no
common prefix, so sharing a Redis with other applications would not be safe. The
bundled cache keeps nothing on disk and needs no backup.

### Using a PostgreSQL you already run

Set `DATABASE_MODE` to `external` and fill in:

| Setting | Default | What it is |
| --- | --- | --- |
| `DATABASE_HOST` | empty | IP address or name of the server that runs PostgreSQL. Not `localhost`, which for a container means the container itself |
| `DATABASE_PORT` | `5432` | Port PostgreSQL is published on |
| `DATABASE_NAME` | `typetype` | Main database of TypeType |
| `DATABASE_USER` | `typetype` | User that owns the databases |
| `DATABASE_PASSWORD` | empty | Its password |

The launcher then starts no PostgreSQL of its own and checks yours before anything else. If something is missing, it stops and says what.

What your PostgreSQL has to offer:

- **Three databases, not one.** Besides the main one, TypeType uses `typetype_downloader` and, with recommendations, `typetype_recommender`. They are created automatically when the user may create databases. Otherwise create them first, owned by that user.
- **The pgvector extension**, for recommendations only. It has to be installed on the server and added to the `typetype_recommender` database, which only a PostgreSQL administrator (superuser) can do. Either the user you give is one, or an administrator runs the commands below once. Without pgvector, set `RECOMMENDER_ENABLED` to `false`.
- **PostgreSQL 17** is what TypeType is made for. The launcher warns on another version and goes on.
- **One TypeType per PostgreSQL server**: the names of the two extra databases are fixed.

The launcher checks all of this on every start and, when something is missing, stops and prints the command to run.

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

Every setting of TypeType can be reached from the settings of this container, without waiting for a new launcher. On Unraid: **Add another Path, Port, Variable, Label or Device**, type Variable.

| Variable you add | Effect |
| --- | --- |
| `TT_ENV_NAME=value` | Writes `NAME=value` to the `.env` file of the stack, for the settings the TypeType documentation tells you to put there |
| `TT_SERVER_NAME=value` | Gives `NAME=value` to the Server container, for the settings the documentation tells you to set "with a Compose override on typetype-server" |
| `TT_TOKEN_`, `TT_DOWNLOADER_`, `TT_RECOMMENDER_`, `TT_LIVE_`, `TT_WEB_` | The same for the other containers |

Removing the variable puts the setting back to its TypeType value. A setting the launcher manages itself (the ones of the tables above, and the secrets) cannot be replaced this way.

To change the containers themselves, create `stack/docker-compose.override.yml` in the appdata folder. The launcher adds it last and keeps it across updates. A path on the left side of a volume in that file is a path on the server, not in the launcher.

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
  stack/                    .env and the Compose files in use
```

Back up the appdata folder, or at least `backups/` and `stack/.env`. These folders hold passwords and keys: do not share them on the network.

## Updates

Update the launcher like any other container. Each image is built for one TypeType version: on its next start, the launcher saves the database to the backups folder, downloads the new TypeType images and recreates what changed. Your data is kept.

A new launcher image is built automatically, at most a day after each TypeType release.

The launcher has its own version number, shown on the first line of its log (`launcher 1.0.0`) and by `tt version`. What changed in each launcher version is in [CHANGELOG.md](CHANGELOG.md) and on the [Releases page](https://github.com/killforby/typetype-aio/releases), next to one entry per packaged TypeType version.

To go back to an earlier version, set `TYPETYPE_VERSION` to it. Read the [rollback page](https://typetype-video.github.io/Docs-TypeType/self-hosting/rollback) of TypeType first: a database that a newer version has already changed may not suit an older one.

## Commands

```bash
docker exec -it TypeType-AIO tt status          # state of every container
docker exec -it TypeType-AIO tt logs            # last lines of every log
docker exec -it TypeType-AIO tt logs -f typetype-server
docker exec -it TypeType-AIO tt restart         # restart the stack
docker exec -it TypeType-AIO tt update          # download the images again
docker exec -it TypeType-AIO tt backup          # save the database now
docker exec -it TypeType-AIO tt down            # remove the TypeType containers
docker exec -it TypeType-AIO tt compose ps      # any "docker compose" command
```

Restore a backup into a new, empty install with the bundled database:

```bash
gzip -dc /mnt/user/appdata/typetype-aio/backups/FILE.sql.gz | \
  docker exec -i TypeType-AIO tt compose exec -T postgres psql -U typetype typetype
```

## Remove

```bash
docker exec TypeType-AIO tt down
```

Then remove the TypeType-AIO container. The data stays in the folders you chose until you delete them.

## Troubleshooting

- **The page loads but sign-in fails or does nothing.** The address in your browser is not accepted. Compare it with the list in the launcher log and add it to `TYPETYPE_URL`.
- **Signed out after every reload.** You use plain HTTP with `AUTH_ALLOW_INSECURE_COOKIES=false`. Set it to `auto` or `true`, or use HTTPS.
- **The start fails with "port is already allocated".** Another container uses the web port. Change `TYPETYPE_WEB_PORT`.
- **"Some services did not become healthy in time".** The launcher prints the last lines of the services concerned. With recommendations, the first start can simply be slow: `tt status` shows where it stands.
- **A TypeType container is still running a few seconds after the launcher stopped.** That is expected. The launcher asks them all to stop at once, and Docker finishes the job even if the launcher is gone first. The token service does not stop by itself and is ended after `STOP_TIMEOUT` seconds, as in the official install. A launcher started in the meantime waits for the stop to end before it starts anything.
- **A container "was stopped by force (code 137)".** Either a stop was still in progress, and the launcher starts it again by itself, or the server ran out of memory.
- **"Cannot reach PostgreSQL" with an external database.** From a container, the address has to be the IP of the server and the port PostgreSQL is published on. `localhost`, or the name of another container, does not work.
- **No WebUI link on the launcher icon.** The launcher has no web page of its own. The link is on the `TypeType-Web` container, or type the address.

## What the launcher changes

The official Compose files and scripts are bundled untouched. The launcher adds one generated file, `stack/docker-compose.aio.yml`, which:

- stores the data in the folders you chose instead of Docker volumes, so that it survives a new Docker image file and is included in your backups;
- does not publish the diagnostic ports of Server, Token and Garage on the server, so that they cannot collide with other containers. Only the web port is published;
- gives the official init script to the init job as its command, because the launcher cannot share a file with it;
- gives the containers short names, the TypeType icon and the WebUI link in the Unraid Docker tab;
- hands the settings the official file does not pass on to their container;
- on Redis, gives the cache a memory cap; with an external database, leaves the bundled PostgreSQL out.

It also generates a random database password on first start, where the official default is a fixed one.

## For maintainers

- `Dockerfile` builds the launcher for one TypeType version (`TYPETYPE_VERSION` build argument) and bundles the official stack files of that tag.
- `rootfs/usr/local/bin/tt` is the launcher and its commands, `rootfs/opt/typetype-aio/lib.sh` its functions.
- `tests/run.sh PATH-TO-A-TYPETYPE-CHECKOUT` runs the launcher against a fake Docker and checks every generated stack with the real `docker compose config`. The workflow runs it against the version it is about to package: if a TypeType change no longer fits the launcher, the build stops instead of publishing an image that cannot start.
- `.github/workflows/build.yml` builds and publishes the image: every day when a new TypeType release exists, on a change of the launcher, or by hand. GitHub pauses scheduled workflows of a repository that has seen no activity for 60 days: re-enable it in the Actions tab if that happens.
- Build locally: `docker build --build-arg TYPETYPE_VERSION=1.24.1 -t typetype-aio:test .`
- `CHANGELOG.md` holds the launcher version (its first version heading) and the text of the matching GitHub release; `tools/changelog.sh` reads and checks it. Every change of the launcher gets a new version and an entry there.
- The step-by-step procedure for publishing an update, in French: [MAINTENANCE.md](MAINTENANCE.md).

## Credits and licenses

TypeType is the work of [Priveetee and the TypeType contributors](https://github.com/TypeType-Video). The launcher downloads their images at run time and does not redistribute them. Each component keeps its own license: see the [list of repositories](https://typetype-video.github.io/Docs-TypeType/project/repositories).

The image bundles the Compose files and init scripts of the [TypeType repository](https://github.com/TypeType-Video/TypeType) (MIT). `icon.png` is the TypeType web app icon, from [TypeType-Frontend](https://github.com/TypeType-Video/TypeType-Frontend) (MIT).

This repository is under the [MIT License](LICENSE).
