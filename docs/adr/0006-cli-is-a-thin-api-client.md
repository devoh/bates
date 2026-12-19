# The CLI is a thin client of the JSON API over HTTPS

Every `bates` control command is an HTTP request to the JSON API on
`https://bates.test`, through Caddy, verified against the system trust
store. The daemon does the work, including filtering such as which log
lines to return; the CLI formats the response.

## Considered Options

  - **A Unix socket or a localhost-only HTTP port** for the CLI.
    Rejected to keep a single API surface, shared with the dashboard and
    any other client.
  - **Logic in the CLI**, such as trimming logs client-side. Rejected
    because the CLI may be rewritten in a language without the Erlang
    runtime, and anything it computes would have to be rewritten with it.
  - **HTTPS through Caddy to the existing API.** Chosen.

## Consequences

The CLI depends on Caddy and the local CA being in place, which is what
`bates setup` provides. `bates setup` is the one command that does local
work, and it only shells out (`sudo`, `caddy trust`). Anything that needs
Elixir or OTP belongs in `batesd`.
