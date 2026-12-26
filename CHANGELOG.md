# Changelog

Changes of this image itself. A new TypeType version does not appear here: the
image is rebuilt for it automatically, and what changed in TypeType is
on the [TypeType releases page](https://github.com/TypeType-Video/TypeType/releases).

The newest version comes first. Versions follow `MAJOR.MINOR.PATCH`:
PATCH for a fix, MINOR for something new that needs no action from you,
MAJOR when you have to do something before or after updating.

## [2.0.0] - 2026-12-26

TypeType now runs in one container instead of nine. **You have to install the container again from the new template**: see [Moving from version 1](README.md#moving-from-version-1). Your data stays where it is and is reused as it is.

### Changed

- Every TypeType service runs inside the TypeType-AIO container, from the official images copied whole into this one. The nine `TypeType-...` containers are gone.
- The container no longer uses the Docker socket.
- The web port is a port of the container (`80`) that you publish, `8082` by default, instead of the `TYPETYPE_WEB_PORT` setting.
- Sign-in works from any address and port the server is opened at. `TYPETYPE_URL` is only needed behind a reverse proxy.
- The database and the recommendation model are mapped at new paths inside the container. The folders on the server do not change.
- An image is published only after it was started for real, with Redis and with Dragonfly.
- The build stops when a TypeType release brings a new service, a new volume or another PostgreSQL generation, instead of publishing an image that would not follow it.

### Removed

- The commands `tt logs`, `tt update`, `tt down` and `tt compose`. The log of the container holds the log of every service.
- The settings `STACK_ON_EXIT`, `CONTAINER_PREFIX`, `AUTO_DETECT_ORIGINS`, `TYPETYPE_VERSION`, `RECOMMENDER_MEMORY_LIMIT`, `LIVE_MEMORY_LIMIT` and `DATABASE_STOP_TIMEOUT`.
- The file `stack/docker-compose.override.yml` is no longer read.

## [1.1.0] - 2026-12-24

### Changed

- The TypeType containers have short names that say what they are: `TypeType-Web`, `TypeType-Server`, `TypeType-Token`, `TypeType-Downloader`, `TypeType-Twitch`, `TypeType-Recs`, `TypeType-Database`, `TypeType-Cache` and `TypeType-Storage`, instead of `typetype-aio-...-1`. On an existing install, the containers are recreated under their new names on the next start. The data is not touched.

### Added

- Setting "Container names" (`CONTAINER_PREFIX`) to change the first part of those names.
- The launcher stops with an explanation when one of those names is already used by another container.

## [1.0.0] - 2026-12-24

First public version.

### Added

- One container that installs, configures and updates the official TypeType stack through the Docker socket.
- Unraid template with a folder of your choice for the configuration, the database, the backups, the downloads and the recommendation model.
- Twitch and recommendations, each switched on or off with one setting.
- Redis as the default cache, Dragonfly as an option.
- Optional use of a PostgreSQL server you already run, checked before TypeType starts.
- Automatic backup of the database before each TypeType update, and `tt backup` for a backup on demand.
- Sign-in addresses of the server detected automatically for local network use.
- Official TypeType settings exposed in the template, and `TT_` prefixes for any other setting.
