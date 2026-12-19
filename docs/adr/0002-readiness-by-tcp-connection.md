# A service is ready when its port accepts a TCP connection

A service with a port moves from `starting` to `up` once a TCP connection
to its assigned port succeeds. The application's GenServer polls every
200ms and gives up after 60 seconds. A service without a port is ready as
soon as its OS process starts.

## Considered Options

  - **Watch stdout for a "Listening on…" line.** Rejected because the
    pattern differs by framework and changes between versions.
  - **Poll the port.** Chosen because it works for anything that listens,
    whatever it prints.

## Consequences

Readiness means "accepting connections," not "fully booted." That's
right for web servers and for Postgres, which only accepts connections
once it can serve them, but a service that binds early and finishes
booting later will be marked `up` too soon.

The 60-second budget starts when a service enters `starting`, not when it
starts waiting on its dependencies, so a slow dependency can't time out
the services waiting on it.
