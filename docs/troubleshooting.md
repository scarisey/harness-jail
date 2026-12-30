# Troubleshooting

## `harness: command not found`

- devenv: run `devenv shell -- harness --version`.
- If you changed `wrapperName`, use that name instead.

## The agent has no network access

Set `enableNetwork = true`. Networking is disabled by default, including DNS.
If you use custom certificates, mount them with `readOnlyPaths` and set
`SSL_CERT_FILE`.

## An allowlisted host is unreachable

- Check that `enableNetwork = true` is also set.
- Patterns match the hostname, not the URL. `https://api.example.com/v1` is
  matched as `api.example.com`.
- Squid normalizes hostnames to lowercase and patterns are translated to
  anchored regular expressions. Use lowercase patterns; a client that sends
  `API.example.com` matches `api.example.com`.
- Squid rejects origin-form proxy requests with `400 Bad Request`; those are
  not recorded in the audit log.
- `*.example.com` does not match `example.com`; list both if needed.
- Verify that the application honors `HTTP_PROXY`, `HTTPS_PROXY`, or `ALL_PROXY`.
  From inside the sandbox, try `curl -v https://the-host/`.
- Only HTTP and HTTPS are proxied. `CONNECT` is restricted to
  `networkFilter.connectPorts` (default `[443]`); SSH and raw TCP to other ports
  do not work while filtering is enabled.
- Loopback is bypassed by default (`NO_PROXY` contains `localhost`,
  `127.0.0.1`, and `::1`). A host-local service on `127.0.0.1` is not reachable:
  run it inside the sandbox, bind it to a non-loopback address, or set
  `networkFilter.noProxy = []` and allowlist `127.0.0.1`.

## The filtering proxy fails to start

The wrapper creates a private proxy directory under `${XDG_RUNTIME_DIR:-/tmp}`
and removes it on exit, together with the host-side `squid` and `socat`
processes. Check that this directory is writable by the user running the
harness.

Squid writes its diagnostics to `cache.log` and `squid.log` in the temporary
proxy directory; `bridge.log` captures `socat` diagnostics and is not
size-capped. These logs are printed on startup failure or proxy failure and
otherwise removed with the temporary directory. When the audit log is enabled,
Squid writes the persistent JSON Lines log directly (no Python helper or FIFO).
The persistent audit log is rotated at session startup, not by size.

A `SIGKILL` cannot be trapped, so it may leave host-side `squid`/`socat`
processes and a stale `harness-jail-proxy.*` directory behind (under
`${XDG_RUNTIME_DIR:-/tmp}`). Remove them manually if needed:

```bash
pkill -u "$USER" -x squid
pkill -u "$USER" -x socat
rm -rf "${XDG_RUNTIME_DIR:-/tmp}"/harness-jail-proxy.*
```

## The agent cannot see my files or credentials

This is intentional. Only `homeDir`, `readOnlyPaths`, `readWritePaths`, the
devenv project root, and the sandbox plumbing are visible from your host files.
Add the paths you need explicitly. `environmentFile` is masked at its original
path inside the sandbox, but symlinks or copies under other mounted paths can
still expose it.

## Environment variables are missing

With `clearEnv = true`, only `environment`, `environmentFile`, and the variables
listed in [Environment variables](concepts/sandbox.md#environment-variables)
reach the sandbox. Set `clearEnv = false` to inherit the host environment.

## Changes in devenv are not visible in the sandbox

Only the project root, `homeDir`, and explicit `readOnlyPaths`/`readWritePaths`
are mounted from your host files. Files outside those paths do not exist inside
the sandbox.

## `devenv shell` fails inside the sandbox

- Check that the host Nix daemon is running and that
  `/nix/var/nix/daemon-socket/socket` exists on the host.
- Confirm that `nix` and `devenv` are on `PATH` inside the sandbox
  (`command -v nix devenv`).
- Make sure the command is run from a directory inside the project so
  `devenv.lock` and `devenv.nix` are visible.
- Check that Nix flakes are enabled; the module sets `NIX_CONFIG` by default, but
  an explicit `environment.NIX_CONFIG` overrides it.
- If evaluation needs to fetch missing inputs or substitutes, enable networking
  or pre-populate the Nix store.

## The sandbox does not work on macOS

Bubblewrap requires Linux. The `copilot` package may build on macOS, but the
sandbox module is Linux-only.
