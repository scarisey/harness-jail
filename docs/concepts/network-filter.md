# Network filtering

Network access is disabled by default. Set `enableNetwork = true` to share the
host network namespace.

To allow only selected hosts, keep `enableNetwork = true` and set
`networkFilter.patterns`:

```nix
{
  services.harness-jail = {
    enableNetwork = true;
    networkFilter.patterns = [
      "api.openai.com"
      "*.openai.com"
    ];
  };
}
```

With patterns set, the sandbox does **not** share the host network namespace. It
gets a loopback-only network and a local proxy endpoint, and the wrapper sets
`HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, and their lowercase forms to point at
that endpoint. These values are applied after `environment` and
`environmentFile`, so they cannot be redirected to another proxy. All six
variables, including `ALL_PROXY`, are set to an `http://127.0.0.1:<port>` URL;
tools that interpret `ALL_PROXY` exclusively as a SOCKS endpoint are not
supported. A filtering proxy runs in the host network namespace and forwards
only requests whose hostname matches the allowlist. Direct connections to
external hosts and DNS queries from inside the sandbox are not available.

`NO_PROXY`/`no_proxy` defaults to `localhost,127.0.0.1,::1`. This keeps
applications that talk to their own local HTTP service working. Because the
sandbox has its own network namespace, a bypassed loopback request stays inside
the sandbox; it does **not** reach host loopback. Host services must listen on a
non-loopback address (and have that address allowlisted) or run inside the
sandbox. Set `networkFilter.noProxy = []` to force loopback through the proxy;
that makes host-local services reachable when `127.0.0.1` is allowlisted, but
breaks clients that require a loopback exclusion.

## Allowlist patterns

Patterns match the request hostname only. They do not match the scheme, path,
query, or port, so allowlisting a host permits plain HTTP to every port on that
host; HTTPS `CONNECT` is limited by `networkFilter.connectPorts`. Squid
normalizes destination hostnames to lowercase before matching, so write
patterns in lowercase; a client that sends a mixed-case host (for example
`API.example.com`) still matches the lowercase pattern. Supported glob syntax
(translated to anchored regular expressions for Squid):

| Syntax | Matches |
| --- | --- |
| `*` | any sequence of characters, including dots |
| `?` | exactly one character |
| `[abc]` | one character from the set |
| `[!abc]` | one character not in the set |

For example, `*.example.com` matches `api.example.com` and
`deep.api.example.com`, but not `example.com` itself. List both patterns when
you need both. Patterns are limited to `A-Za-z0-9._-*?[]!` and 255 bytes; use
punycode for internationalized names. The filter matches the name the client
sends, not the resolved address. Use lowercase spelling without a trailing dot
when possible.

Because matching is on the requested name, an allowlisted name can resolve to a
private or link-local address (DNS rebinding). Only allowlist names you trust.

## Proxy protocol behavior

Only clients that honor the standard proxy environment variables can use the
network. Applications that ignore them fail closed. QUIC/HTTP3 and other
non-HTTP protocols are not proxied. HTTPS uses `CONNECT`, which is restricted
to `networkFilter.connectPorts` (default `[443]`); tunnelling raw TCP to other
ports is refused by the proxy. There is no TLS interception, so the sandbox
still validates the real server certificate.

Squid rejects origin-form proxy requests (for example `GET /path HTTP/1.1`
with a `Host` header) with `400 Bad Request`; those malformed requests are not
recorded in the audit log. Other URI forms are handled natively by Squid and
audited only when they reach an allow/deny decision, without path or query
data in any audit field.

## Loopback, private addresses, and ports

Allowlisting a private address grants access to everything the harness user can
reach at that address. Loopback is excluded from the proxy by default; if you
set `networkFilter.noProxy = []` and allowlist `127.0.0.1`, every host-local
port becomes reachable through the proxy.

The port used by the in-sandbox relay and the host-side proxy is chosen
dynamically on each invocation (a high unprivileged port), and the `*_PROXY`
variables are built from that same runtime value, so nothing relies on a fixed
port such as `8888`. The host proxy address and port are retried if startup
collides with another listener.

## Shared-host security

The host-side proxy listens on a random `127.x.y.z` address without
authentication, so on a shared host any local user can connect to it. They
cannot reach destinations outside the allowlist, but they can use it for the
allowlisted destinations and for allowlisted host-local services. Restrict
`127.0.0.0/8` access with firewall rules if other local users are untrusted.

`networkFilter.patterns` requires `enableNetwork = true`. An empty list disables
filtering and restores normal `enableNetwork` behavior.

## Network URL audit log

Set `networkFilter.logFile` to an absolute host path without whitespace to
record proxied requests as JSON Lines:

```nix
{
  services.harness-jail = {
    enableNetwork = true;
    networkFilter = {
      patterns = [
        "api.openai.com"
        "*.openai.com"
      ];
      logFile = "/var/log/harness-jail/audit.jsonl";
    };
  };
}
```

The audit log is opt-in and requires `enableNetwork = true` and non-empty
`networkFilter.patterns`. It records requests from all processes in the sandbox
(the wrapped CLI and tools it spawns), including allowed requests and denied
attempts:

```json
{"timestamp":"2026-12-25T12:34:56.789Z","decision":"allowed","reason":"-","scheme":"https","host":"api.example.com","port":443}
{"timestamp":"2026-12-25T12:34:57.001Z","decision":"denied","reason":"host_not_allowlisted","scheme":"https","host":"blocked.example","port":443}
```

- `decision` is `allowed` or `denied`.
- `reason` is `-` for allowed requests and `host_not_allowlisted` or
  `connect_port_not_allowed` for denied requests.
- `scheme` is `http` for plain HTTP proxy requests and `https` for `CONNECT`.
  HTTPS paths, queries, headers, and bodies are never visible because there is
  no TLS interception; only `scheme://host:port` is logged. Plain HTTP paths
  and queries are also omitted.
- `CONNECT` is recorded as `https` by convention, including when
  `connectPorts` allows a non-443 port.
- The readiness probe, Squid internal diagnostics, loopback traffic bypassed
  through `noProxy`, and Nix daemon fetches are not logged.
- Requests Squid rejects as malformed (including origin-form requests) are not
  logged.
- Hostnames are normalized to lowercase by Squid.

### Rotation and retention

Rotation is handled by Squid and triggered at session startup: when the active
file contains data and `logMaxFiles > 0`, the wrapper asks Squid to rotate
before the sandbox starts. The active file becomes `<logFile>.0`, older
generations shift, and generations beyond the retention count are deleted
during preflight. There is no size threshold; a long session can grow the
active file until the next session rotates it. `logMaxFiles` configures the
retention:

| Option | Default | Description |
| --- | --- | --- |
| `networkFilter.logMaxFiles` | `5` | Number of rotated generations `<logFile>.0` through `<logFile>.(N-1)` to retain. `0` keeps only the active file and deletes existing generations at startup. |

New files are created with mode `0600` and existing active/generation files are
tightened to `0600` by the preflight. The parent directory must already exist
and be writable. If the log cannot be prepared or rotated, the wrapper refuses
to start the sandbox. If Squid fails or cannot write its access log during a
session, the harness is stopped and the wrapper exits non-zero rather than
silently losing audit entries. Only one session may write or rotate a given log
at a time; no locking is provided. Symlinks and non-regular files are rejected,
but hardlinks to the log from other host paths are not detected; treat the host
filesystem as trusted.

When the log path lies under a path mounted inside the sandbox (for example the
project root, `homeDir`, `readWritePaths`/`readOnlyPaths`, or a runtime
read-write path), the active file and every rotation path are masked with
empty read-only bind mounts so the sandbox cannot read or modify them. Prefer
storing the log outside mounted paths when possible.

## Host files and certificates

Even with networking disabled, the sandbox mounts `/etc/resolv.conf`,
`/etc/hosts`, `/etc/nsswitch.conf`, `/etc/os-release`, and the Nix CA bundle at
`/etc/ssl/certs/ca-certificates.crt`. Those files reveal host network, DNS, and
OS metadata; see [Default mounts](sandbox.md#default-mounts). The host's custom CA
certificates are not included. If you need them, mount a bundle with
`readOnlyPaths` and point `SSL_CERT_FILE` at it.
