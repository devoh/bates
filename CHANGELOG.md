# Changelog

All notable changes to Bates are recorded here. The format follows
[Keep a Changelog][], and versions follow [Semantic Versioning][].

[Keep a Changelog]: https://keepachangelog.com/en/1.1.0/
[Semantic Versioning]: https://semver.org/spec/v2.0.0.html

## [Unreleased]

Bates runs multiple local applications side by side, each served over
HTTPS at its own `.test` hostname, and starts them on demand.

### Added

- Applications and their services configured in one TOML file, with
  ports assigned through `$PORT`.
- On-demand startup: a request to an application's hostname starts it,
  showing each service's progress on a loading page.
- HTTPS for every application through Caddy, with a locally trusted
  certificate authority.
- Service dependencies through `depends_on`. Services start in
  dependency order, and a service waiting on its dependencies shows
  as `waiting`.
- Middleware for `asdf`, `direnv`, and Shakapacker.
- A PostgreSQL addon that runs a per-application database and exports
  `PGHOST` and `PGPORT` to the services that depend on it.
- A dashboard showing each application and service, with controls to
  start, stop, and restart them.
- The `bates` CLI, with `setup`, `status`, `up`, `down`, `restart`,
  `env`, `logs`, and `info` commands. Commands resolve the application
  from the current directory when it isn't named.
- Graceful stops: services get `SIGTERM` and ten seconds to exit before
  `SIGKILL`, and PostgreSQL gets a fast shutdown.

[Unreleased]: https://github.com/devoh/bates/commits/master
