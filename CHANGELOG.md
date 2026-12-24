# Changelog

Changes of the launcher itself. A new TypeType version does not appear here: the
launcher image is rebuilt for it automatically, and what changed in TypeType is
on the [TypeType releases page](https://github.com/TypeType-Video/TypeType/releases).

The newest version comes first. Versions follow `MAJOR.MINOR.PATCH`:
PATCH for a fix, MINOR for something new that needs no action from you,
MAJOR when you have to do something before or after updating.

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
