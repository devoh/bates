# A service runs as one shell invocation that ends in `exec`

Middleware compiles a service into a `ProcessInvocation`: environment
variables, prologue commands, and the command itself. Bates runs the
prologue and the command in a single shell, with the command prefixed by
`exec`. Environment variables go through erlexec's `env` option rather
than `export` lines in the shell string.

## Considered Options

  - **Separate invocations for setup and the command.** Rejected because
    prologue side effects — sourcing asdf, changing `PATH` — must be
    visible to the command.
  - **Exporting variables in the shell string.** Rejected because every
    value would need shell escaping. erlexec's `env` merges with the
    inherited environment, so prologue commands still see the values.
  - **One shell, `exec` last, `env` through erlexec.** Chosen.

## Consequences

Because of `exec`, the OS process Bates tracks is the service itself,
not a wrapping shell, so signals reach it directly. A prologue command
that fails doesn't stop the command from running; the prologue is joined
with `;`, not `&&`.
