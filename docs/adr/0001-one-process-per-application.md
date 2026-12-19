# One process manages every service in an application

Each configured application gets a single `Bates.App` GenServer, and that
process owns the lifecycle of all of its services: spawning, readiness
polling, log buffers, port assignment, exports, and dependency ordering.
Services are entries in the GenServer's state, keyed by service name, not
processes of their own.

## Considered Options

  - **A GenServer per service**, supervised under the application.
    Rejected because the application-level behavior — derived status,
    dependency ordering, export seeding, the paused flag — would need the
    service processes to coordinate with each other or with a parent
    that reads all of their state anyway.
  - **A GenServer per application.** Chosen when multi-service support
    landed, for the simpler architecture.

## Consequences

Anything that needs to see several services at once is a function over
one process's state, with no messaging between processes. The cost is
size: `source/lib/bates/app.ex` is over a thousand lines and is where
most new lifecycle work lands. Per-service start and stop are calls on
the application's GenServer, not on a service process.
