# The server is a Mix release and the CLI is an escript

Bates ships two binaries. `batesd` is a Mix release that boots the OTP
application, Caddy, and the control interface. `bates` is an escript that
only talks to a running `batesd`.

## Considered Options

  - **One escript with a `bates start` command** that boots the OTP
    application. Built and merged, then removed: escripts don't package
    dependencies' `priv/` directories, and erlexec needs its compiled
    helper from there (see
    [ADR 0003](0003-services-spawned-through-erlexec.md)).
  - **A single-file packager** such as Burrito or Bakeware. Rejected to
    avoid new packaging dependencies.
  - **A plain Mix release for the server, an escript for the CLI.**
    Chosen. The escript sets `app: nil`, so control commands start
    quickly without booting the server's dependencies.

## Consequences

There are two build steps, and the release carries ERTS, so it's tens of
megabytes. The release's generated launcher is replaced by a wrapper
that takes only `--config` and refuses to start when epmd already lists
a `batesd` node, since a second daemon would otherwise die on the node
name clash before any Bates code ran. The prerequisite checks for
`caddy` and `/etc/resolver/test` run when `batesd` starts, not in the
CLI.
