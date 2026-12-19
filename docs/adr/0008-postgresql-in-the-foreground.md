# The PostgreSQL addon runs `postgres` in the foreground

The `postgresql` addon's service runs `postgres -D "$PGDATA" -p $PORT -k
"$PGDATA"` directly, with its data directory at
`<application root>/.bates/postgresql`. Its prologue runs `initdb` only
when the data directory has no `PG_VERSION`, and removes
`postmaster.pid` only when the process it names is gone.

## Considered Options

  - **`pg_ctl start`.** Rejected because it daemonizes, leaving a
    process erlexec isn't supervising and Bates can't stop.
  - **`postgres` in the foreground.** Chosen, so it behaves like any
    other service: its logs land in the service's buffer and it stops
    with its application.

## Consequences

The socket directory is the data directory, so applications that each
run Postgres don't collide in `/tmp`. The addon uses whichever `postgres`
is on `PATH`; pinning a version is done with the `asdf` middleware and
`.tool-versions`. Data persists until someone deletes `.bates/` by hand.
