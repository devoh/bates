# Services are spawned through erlexec

Every OS process Bates runs, user services and Caddy alike, is started
with `:exec.run_link/2`, and services are stopped by killing their
process group.

## Considered Options

  - **`Port.open`** from the standard library. Rejected because services
    usually run behind `bash -c` or `npx` wrappers, and Bates must
    terminate the whole process tree, not just the shell. Ports don't
    offer process-group kill.
  - **erlexec.** Chosen for group kill, linked exit notification, and
    stdout and stderr delivered as messages.

## Consequences

erlexec ships a compiled C helper in its `priv/` directory, which an
escript can't carry. That's why the server is a Mix release (see
[ADR 0005](0005-daemon-as-mix-release.md)).
