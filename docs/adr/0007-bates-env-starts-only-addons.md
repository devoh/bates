# `bates env` starts only an application's addons

`bates env <app>` calls `POST /processes/<name>/env`, which starts the
application's addons if they're down, waits until each is ready or has
failed, and returns the merge of two kinds of exports: static exports,
derived from configuration without running anything (such as `HOST`),
and the dynamic exports of the running addons (such as `PGPORT`). It
never starts the application's own services; that's `bates up`.

## Considered Options

  - **Start the whole application and return once every service had
    spawned.** The first design, through the start endpoint. Replaced
    because a slow or crashing application service held up `cd` under
    direnv, and because returning at spawn could hand a shell a `PGPORT`
    with nothing listening on it yet.
  - **Give every middleware a pure "what would you export" function.**
    Rejected at first as a second contract on every middleware. It came
    back in narrower form as the optional `static_exports/1` callback,
    which only middleware with configuration-derived values implement.
  - **Start only the addons, wait for readiness, and add static
    exports.** Chosen.

## Consequences

Entering a directory stays fast and doesn't fail when the application
itself is broken, and `HOST` keeps flowing while you debug a crash.
Exports that only an application service would publish aren't available
to `bates env`; today only addons publish dynamic exports.
