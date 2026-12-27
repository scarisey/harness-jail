# harness-jail

**WORK IN PROGRESS**

Run LLM coding agents inside a small, declarative
[Bubblewrap](https://github.com/containers/bubblewrap) sandbox, integrated with
[devenv](https://devenv.sh).

You bring the CLI — Copilot, opencode, or anything else — and the devenv module
builds a wrapper that runs it in a jail with only the files, environment, and
network access you allow.

- [What it does](#what-it-does)
- [Requirements](#requirements)
- [Quick start](#quick-start)
- [Copier template](#copier-template)
- [How the sandbox works](#how-the-sandbox-works)
- [Using `devenv shell` inside the sandbox](#using-devenv-shell-inside-the-sandbox)
- [Module reference](#module-reference)
- [Packages and overlay](#packages-and-overlay)
- [Recipes](#recipes)
- [Examples](#examples)
- [Troubleshooting](#troubleshooting)
- [Development](#development)

## What it does

| Piece | What it gives you |
| --- | --- |
| `harness-jail` module | Wraps any CLI in a Bubblewrap sandbox. Installs a `harness` command as a devenv script. |
| `copilot` package | GitHub Copilot CLI, available through the flake or the overlay. |

By default the sandbox:

- starts from an empty environment;
- does not mount the host home directory; note that `/etc/nix/nix.conf` is
  mounted by default and may contain access tokens (disable it with
  `mountNixConf = false`);
- sees the Nix store read-only and a throwaway `/tmp`;
- has no network access, although host resolver, hosts, name-service, and OS
  metadata files are mounted read-only (see
  [Default mounts](#default-mounts));
- has a dedicated, persistent `homeDir` bind-mounted read-write;
- has read-only access to the host Nix daemon socket and, by default,
  `nix.conf`;
- includes `nix` and `devenv` so `devenv shell` can run inside the sandbox.

Network access and extra host paths are opt-in.

## Requirements

- Linux. The sandbox relies on Bubblewrap, which is Linux-only.
- Nix with flakes enabled.
- devenv.
- A running Nix daemon if you want to use `devenv shell` inside the sandbox.
- Bubblewrap itself is added automatically; you do not need to install it.

## Quick start

### 1. Add the flake input

Add the input to `devenv.yaml`:

```yaml
inputs:
  nixpkgs:
    url: github:cachix/devenv-nixpkgs/rolling
  harness-jail:
    url: github:scarisey/harness-jail
    flake: true
```

### 2. Configure your project

Import the module and configure it in `devenv.nix`:

```nix
{
  inputs,
  pkgs,
  ...
}: {
  imports = [ inputs.harness-jail.devenvModules.harness-jail ];
  overlays = [ inputs.harness-jail.overlays.default ];

  services.harness-jail = {
    enable = true;
    package = pkgs.copilot;
    command = "copilot";
    enableNetwork = true;
  };
}
```

`homeDir` defaults to `.home` under the project root and is created on first
run. The project root is mounted read-write automatically, so agents can edit
the current project.

> **Warning:** Because the project root is writable inside the sandbox, the
> agent can modify files that will later be executed **outside** the sandbox
> with your user privileges: `devenv.nix`, lockfiles, `.git/hooks`, build
> scripts, `Makefile`, and so on. Inspect `git diff` before running
> `devenv shell`, `git commit`, or project scripts outside the sandbox, and
> keep secrets outside writable project paths when possible.

Run the wrapper with:

```sh
devenv shell -- harness --version
```

The devenv harness module never starts a service; it only installs the wrapper as
a devenv script.

## Copier template

The [`templates/devenv-opencode`](./templates/devenv-opencode) template creates
a devenv project with `opencode` and `harness-jail`.

Generate a project with [Copier](https://copier.readthedocs.io/):

```sh
nix run github:scarisey/harness-jail#template-init -- my-agent
# or, from a local checkout:
nix run .#template-init -- my-agent
# or directly with Copier:
copier copy --vcs-ref main gh:scarisey/harness-jail my-agent
# or, from a local checkout:
copier copy templates/devenv-opencode my-agent

cd my-agent
devenv shell -- harness --version
```

The template asks only for the project name. `harness-jail` is always taken
from `github:scarisey/harness-jail`, and `opencode` comes from nixpkgs as
`pkgs.opencode` (there is no separate `opencode` input). It creates:

- `devenv.yaml` — devenv inputs for `nixpkgs` and `harness-jail`;
- `devenv.nix` — imports `harness-jail` and configures the sandbox for
  `pkgs.opencode`;
- `.home/.gitkeep` — the persistent sandbox home directory.

Commit the generated `devenv.lock` after the first `devenv shell` to pin the
inputs.

## How the sandbox works

### Wrapper

The module builds a wrapper named `harness` (configurable with `wrapperName`).
Arguments passed to `harness` are forwarded to the configured `command` after
any `services.harness-jail.args`.

The wrapper is installed as a devenv script. It sources `environmentFile`
outside Bubblewrap, prepares the Nix access paths, and starts the sandboxed
command.

#### Runtime read-write paths

The repository's development shell sets
`HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS` to the current directory so the
checkout can be mounted without baking an absolute path into the flake. It is
a colon-separated list of existing host directories bind-mounted read-write at
the same path; paths containing `:` are unsupported, and missing directories
are ignored. The wrapper consumes and unsets the variable before launching the
sandbox, so it never reaches the sandboxed process.

Only wrappers built with `allowRuntimeReadWritePaths = true` (used by the
development shell) honor this variable. Regular devenv module wrappers ignore
it and unset it, so an inherited value cannot change their mounts. This is not
a sandbox boundary: the caller already runs on the host with the same user.

### Home directory and state

`homeDir` is bind-mounted read-write at the same path inside the sandbox. When
the environment is cleared, `HOME` is set to this directory, so application
state stored there persists between runs. In devenv it defaults to `.home`
under the local project root.

The sandbox also gets a temporary writable `/tmp` (a tmpfs), discarded when the
sandbox exits, unless you mount a host path there. To use a different in-sandbox
home, set `services.harness-jail.environment.HOME` and make sure that directory
is reachable through `homeDir`, `readOnlyPaths`, or `readWritePaths`.

#### Default mounts

The wrapper mounts the following paths in addition to any explicit
configuration:

| Path | Mode | Notes |
| --- | --- | --- |
| `/nix/store` | read-only | Nix store closure. |
| `/nix/var/nix/daemon-socket` | read-only, if present | Host Nix daemon socket; this is a deliberate privilege grant. |
| `/etc/nix/nix.conf` | read-only, if present | Host Nix configuration; may contain `access-tokens` or other secrets. Disable with `mountNixConf = false`. |
| `/etc/resolv.conf`, `/etc/hosts`, `/etc/nsswitch.conf`, `/etc/os-release` | read-only, if present | Host network, DNS, name-service, and OS metadata, exposed even when networking is disabled. |
| `/etc/ssl/certs/ca-certificates.crt` | read-only | Nix CA bundle; host custom CAs are not included. |
| `/dev`, `/proc` | new filesystems | Minimal device and process views. |
| `/tmp` | writable tmpfs | Discarded when the sandbox exits. |
| `/bin/sh`, `/usr/bin/env` | symlinks | Point to Nix store binaries, not to host `/bin` or `/usr`. |
| `homeDir` | read-write | Persistent sandbox home. |
| devenv project root, `readWritePaths` | read-write | The project root is automatic in devenv; extra paths are opt-in. |
| `readOnlyPaths` | read-only | Explicit host paths. |
| `/run/harness-jail/proxy.sock` | read-only, filtering only | The only network path out of the sandbox when filtering is enabled. |
| `environmentFile` | empty read-only bind | Masks the file at its original path inside the sandbox. |

The host home directory is not visible unless you explicitly mount it. Keep in
mind that the writable project root lets the agent modify files that will be
executed outside the sandbox on your next `devenv shell`, `git commit`, or build
command. Review `git diff` before running those commands, and keep secrets
outside writable mounts: masking `environmentFile` prevents reading it inside the
sandbox but does not prevent modification through another writable path or
copy.

### Environment variables

With `clearEnv = true` (the default), the host environment is discarded. Only
these variables reach the sandbox:

- `HOME`, set to `homeDir`;
- `PATH`, built from `extraPackages` and the wrapped package (the devenv module
  adds `nix` and `devenv`);
- `NIX_REMOTE = "daemon"` and
  `NIX_CONFIG = "experimental-features = nix-command flakes"` (overridable via
  `environment`);
- `SSL_CERT_FILE`, `REQUESTS_CA_BUNDLE`, and `CURL_CA_BUNDLE`, set to the Nix CA
  bundle;
- `TERM` and `COLORTERM`, copied from the host when set, so terminal UIs keep
  their terminal metadata;
- values from `environmentFile`;
- values from `environment`.

Built-in defaults and host terminal variables are applied first, then
`environmentFile`, then explicit `environment` values. This means an env file
can override `HOME`, the CA variables, `TERM`/`COLORTERM`, and the base `PATH`,
while explicit `environment` values (including the module's Nix defaults) still
take precedence over both. The wrapper always
prepends the wrapped package and `extraPackages` to `PATH`, so the command and
its tools remain runnable.

Set `clearEnv = false` to inherit the host environment. In that case there is no
default `HOME` override.

`environmentFile` points to a shell-compatible file that is read at runtime and
is not copied into the Nix store. With `clearEnv = true`, it is sourced in an
intermediate shell where `HOME` is initialized to `homeDir` and `PATH` contains
the wrapped package and `extraPackages`. When the host has them set, `TERM` and
`COLORTERM` are seeded before the file is sourced. Other host environment
variables are not available while it is sourced. The file can use `$HOME` and
`$PATH`, and can override both for the sandbox; explicit `environment` values
still win. With `clearEnv = false`, it sees the inherited host environment.

The file is sourced outside the sandbox and then masked at its original path
inside the sandbox, so the sandboxed process cannot read it even when it lives
under `homeDir`, `readWritePaths`, or the devenv root. The file must be readable
by the user or service that runs the harness. A symlink or duplicate copy under
another mounted path is still readable; store secrets outside mounted paths when
possible.

### Network and certificates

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

Allowlisting a private address grants access to everything the harness user can
reach at that address. Loopback is excluded from the proxy by default; if you
set `networkFilter.noProxy = []` and allowlist `127.0.0.1`, every host-local
port becomes reachable through the proxy.

The port used by the in-sandbox relay and the host-side proxy is chosen
dynamically on each invocation (a high unprivileged port), and the `*_PROXY`
variables are built from that same runtime value, so nothing relies on a fixed
port such as `8888`. The host proxy address and port are retried if startup
collides with another listener.

The host-side proxy listens on a random `127.x.y.z` address without
authentication, so on a shared host any local user can connect to it. They
cannot reach destinations outside the allowlist, but they can use it for the
allowlisted destinations and for allowlisted host-local services. Restrict
`127.0.0.0/8` access with firewall rules if other local users are untrusted.

`networkFilter.patterns` requires `enableNetwork = true`. An empty list disables
filtering and restores normal `enableNetwork` behavior.

#### Network URL audit log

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

Even with networking disabled, the sandbox mounts `/etc/resolv.conf`,
`/etc/hosts`, `/etc/nsswitch.conf`, `/etc/os-release`, and the Nix CA bundle at
`/etc/ssl/certs/ca-certificates.crt`. Those files reveal host network, DNS, and
OS metadata; see [Default mounts](#default-mounts). The host's custom CA
certificates are not included. If you need them, mount a bundle with
`readOnlyPaths` and point `SSL_CERT_FILE` at it.

### Default tools

The sandbox includes a small set of common tools:

```text
bash coreutils gnugrep gnused gawk findutils diffutils gnutar gzip which git curl ripgrep
```

The devenv module additionally provides `nix` and `devenv` on `PATH`.

`/bin/sh` and `/usr/bin/env` are symlinked to Nix binaries. Apart from the
mounted files listed in [Default mounts](#default-mounts), no host `/usr`,
`/bin`, or `/etc` contents are exposed, and no setuid binaries are available.

## Using `devenv shell` inside the sandbox

The devenv module makes the `nix` and `devenv` CLIs available inside the
sandbox and mounts:

- `/nix/store` read-only;
- `/nix/var/nix/daemon-socket` read-only, when it exists;
- `/etc/nix/nix.conf` read-only, when it exists, unless
  `mountNixConf = false`. The host file can contain `access-tokens`; disabling
  it keeps `NIX_REMOTE` and `NIX_CONFIG` from the module, and additional
  settings can be passed through `environment.NIX_CONFIG`.

It also defaults `NIX_REMOTE` to `daemon` and enables flakes through
`NIX_CONFIG`, so the project can be evaluated from inside the jail:

```sh
cd /path/to/project
devenv shell -- harness
# then, inside the agent or a harness command:
devenv shell -- <command>
```

The outer `devenv shell` provides the harness script. The inner `devenv shell`
re-evaluates the project, using the writable project root for `.devenv` and the
persistent `homeDir` for Nix and devenv caches. The host environment of the
outer shell is not forwarded because `clearEnv` is true.

If a command needs network access during the inner `devenv shell` invocation,
enable networking as needed:

```nix
services.harness-jail.enableNetwork = true;
```

> **Security note:** The Nix daemon runs outside the Bubblewrap sandbox. Giving
> the sandbox access to its socket lets processes inside request arbitrary Nix
> builds and store operations. Fetches and builds performed by the daemon also
> do not go through `networkFilter`. Treat Nix daemon access as a deliberate
> privilege grant. If that level of access is not acceptable for a project, do
> not use this module's automatic Nix bindings for that project (or remove the
> daemon-socket bind from `modules/harness/sandbox.nix`).

> **Security note (project files):** The writable project root is also a
> privilege boundary issue. Files changed by the agent, such as `devenv.nix`,
> lockfiles, `.git/hooks`, or build scripts, can execute outside the sandbox
> with your user privileges on the next `devenv shell`, `git commit`, or build.
> Inspect `git diff` before running those commands outside the sandbox.

## Module reference

### `services.harness-jail`

Available as `devenvModules.harness-jail`.

| Option | Type | Default | Description |
| --- | --- | --- | --- |
| `enable` | bool | `false` | Enable the sandbox wrapper. |
| `package` | package | — | Package providing the CLI to wrap. **Required.** |
| `command` | string | — | Executable name to run inside the sandbox. **Required.** |
| `wrapperName` | string | `"harness"` | Name of the installed wrapper command. |
| `args` | list of string | `[]` | Arguments prepended to the executable. |
| `extraPackages` | list of package | common tools + `nix` + `devenv` | Packages added to `PATH` inside the sandbox. |
| `enableNetwork` | bool | `false` | Share the host network namespace, or enable the allowlist proxy when `networkFilter.patterns` is set. |
| `networkFilter.patterns` | list of string | `[]` | Hostname allowlist globs translated to Squid regex ACLs; use lowercase because Squid normalizes hostnames. Requires `enableNetwork = true`; empty disables filtering. |
| `networkFilter.connectPorts` | list of port | `[443]` | Destination ports allowed for `CONNECT` (HTTPS). Must not be empty. |
| `networkFilter.noProxy` | list of string | `["localhost" "127.0.0.1" "::1"]` | Hosts exported as `NO_PROXY`/`no_proxy` when filtering is enabled; empty forces everything through the proxy. Entries must not contain commas or whitespace when filtering is enabled. |
| `networkFilter.logFile` | string or null | `null` | Absolute host path for an opt-in JSON Lines network audit log. Requires `enableNetwork = true` and non-empty `networkFilter.patterns`; must not contain whitespace. |
| `networkFilter.logMaxFiles` | integer ≥ 0 | `5` | Number of rotated audit log generations (`<logFile>.0`…`<logFile>.(N-1)`) to keep; `0` keeps only the active file. |
| `readOnlyPaths` | list of path | `[]` | Host paths mounted read-only at the same path. |
| `readWritePaths` | list of path | `[]` | Host paths mounted read-write at the same path. |
| `clearEnv` | bool | `true` | Discard the host environment. |
| `mountNixConf` | bool | `true` | Mount host `/etc/nix/nix.conf` read-only. It may contain tokens; set to `false` to omit it. |
| `environment` | attrs of string | `{}` | Environment variables set in the sandbox. |
| `environmentFile` | string or null | `null` | Runtime env file sourced with `HOME` and base `PATH` when `clearEnv = true`, then masked inside the sandbox. |
| `homeDir` | path | `<project>/.home` | Persistent home directory. Cannot be null. |

## Packages and overlay

The flake exposes `packages.<system>.copilot` and an overlay adding `copilot`:

```nix
{
  overlays = [ inputs.harness-jail.overlays.default ];
  packages = [ pkgs.copilot ];
}
```

`copilot` is unfree. Enable it with `nixpkgs.config.allowUnfree = true`, or set
`NIXPKGS_ALLOW_UNFREE=1` when building it directly.

Build it with:

```sh
NIXPKGS_ALLOW_UNFREE=1 nix build --impure .#copilot
```

## Recipes

### Load secrets from a file

```nix
{
  services.harness-jail = {
    enable = true;
    package = pkgs.copilot;
    command = "copilot";
    enableNetwork = true;
    environmentFile = "/run/secrets/copilot.env";
  };
}
```

The file is read at runtime and is not copied into the Nix store. Use a runtime
path such as `/run/secrets/copilot.env`. The file is masked at its original path
inside the sandbox, but it should still live outside `homeDir`, `readWritePaths`,
and the devenv project root when possible. The file should contain
shell-compatible assignments:

```sh
export COPILOT_GITHUB_TOKEN="ghp_..."
```

### Give the agent access to a project

In devenv, the project root is mounted read-write automatically. For extra
paths outside the project:

```nix
{
  services.harness-jail = {
    enable = true;
    package = pkgs.copilot;
    command = "copilot";
    enableNetwork = true;
    readWritePaths = [ "/home/me/src/other-project" ];
  };
}
```

### Restrict network access to an allowlist

```nix
{
  services.harness-jail = {
    enable = true;
    package = pkgs.opencode;
    command = "opencode";
    enableNetwork = true;
    networkFilter.patterns = [
      "api.openai.com"
      "*.openai.com"
      "api.anthropic.com"
    ];
  };
}
```

The sandbox can reach only the listed hostnames, through the built-in proxy.
Add every provider, package registry, and local service the harness needs. If a
workflow relies on non-HTTP protocols or a tool that ignores proxy environment
variables, it will not work under filtering; use `enableNetwork = true` without
patterns for unrestricted networking instead. `CONNECT` (HTTPS) is limited to
`networkFilter.connectPorts`, which defaults to `[443]`.

Loopback is excluded from the proxy by default, so a host-local service is not
reachable this way. Run it inside the sandbox or bind it to a non-loopback
address and allowlist that address. Alternatively, set
`networkFilter.noProxy = []` and allowlist `127.0.0.1`; note that this breaks
applications that rely on a loopback bypass for their own local service.

### Run a custom tool

`harness-jail` is not tied to an LLM CLI:

```nix
{
  services.harness-jail = {
    enable = true;
    package = pkgs.hello;
    command = "hello";
  };
}
```

### Use custom CA certificates

```nix
{
  services.harness-jail = {
    enable = true;
    package = pkgs.copilot;
    command = "copilot";
    enableNetwork = true;
    readOnlyPaths = [ "/etc/ssl/certs/my-ca.pem" ];
    environment.SSL_CERT_FILE = "/etc/ssl/certs/my-ca.pem";
  };
}
```

### Change the wrapper name

```nix
{
  services.harness-jail.wrapperName = "agent";
}
```

Then run `agent` instead of `harness`.

### Run `devenv shell` inside the sandbox

The module already provides `nix`, `devenv`, the daemon socket, `nix.conf`
(unless disabled with `mountNixConf = false`), and a persistent `HOME`, so no
extra configuration is needed for the basic case.
For example, with a project tool exposed through `devenv shell`:

```nix
{
  packages = [ pkgs.hello ];

  services.harness-jail = {
    enable = true;
    package = pkgs.opencode;
    command = "opencode";
    enableNetwork = true;
    homeDir = ./.home;
  };
}
```

From inside the agent's shell (or through a diagnostic wrapper configured with
`command = "bash"` and `args = [ "-lc" ]`), verify:

```sh
cd /path/to/project
devenv shell -- hello
devenv shell -- nix --version
```

## Examples

The [`example/`](./example) directory contains complete setups:

| Example | Demonstrates |
| --- | --- |
| [`devenv-copilot`](./example/devenv-copilot) | Copilot CLI with a secret env file stored outside the project root and the project mounted read-write. |
| [`devenv-opencode-simple`](./example/devenv-opencode-simple) | Minimal opencode setup with `devenv shell`. |

The `devenv-copilot` example reads its secret from SecretSpec, which can ask for
the value on the first `devenv shell` prompt. Keeping the secret outside the
project means the sandbox cannot read it, even though the project is mounted
read-write. Both examples import the module through the flake input declared
in `devenv.yaml`.

## Troubleshooting

### `harness: command not found`

- devenv: run `devenv shell -- harness --version`.
- If you changed `wrapperName`, use that name instead.

### The agent has no network access

Set `enableNetwork = true`. Networking is disabled by default, including DNS.
If you use custom certificates, mount them with `readOnlyPaths` and set
`SSL_CERT_FILE`.

### An allowlisted host is unreachable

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

### The filtering proxy fails to start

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

### The agent cannot see my files or credentials

This is intentional. Only `homeDir`, `readOnlyPaths`, `readWritePaths`, the
devenv project root, and the sandbox plumbing are visible from your host files.
Add the paths you need explicitly. `environmentFile` is masked at its original
path inside the sandbox, but symlinks or copies under other mounted paths can
still expose it.

### Environment variables are missing

With `clearEnv = true`, only `environment`, `environmentFile`, and the variables
listed in [Environment variables](#environment-variables) reach the sandbox. Set
`clearEnv = false` to inherit the host environment.

### Changes in devenv are not visible in the sandbox

Only the project root, `homeDir`, and explicit `readOnlyPaths`/`readWritePaths`
are mounted from your host files. Files outside those paths do not exist inside
the sandbox.

### `devenv shell` fails inside the sandbox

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

### The sandbox does not work on macOS

Bubblewrap requires Linux. The `copilot` package may build on macOS, but the
sandbox module is Linux-only.

## Development

On Linux, enter the default development shell with:

```sh
nix develop
```

It provides `opencode` inside the bubblewrapped `harness` wrapper, plus
development tools (`nix`, `devenv`, `bubblewrap`, `copier`, `alejandra`, `git`,
`curl`, and `jq`). The repository is mounted read-write in the sandbox; the
sandbox home is the repository's `.home` directory.

```sh
# Run the sandboxed agent against this repository
harness

# Evaluate and run the checks (including the NixOS VM integration test)
NIXPKGS_ALLOW_UNFREE=1 nix flake check --impure

# Build the package
NIXPKGS_ALLOW_UNFREE=1 nix build --impure .#copilot

# Update package versions
nix develop .#updateShell
./nix/packages/copilot/update.sh

# Format Nix sources
nix fmt
```

The `updateShell` includes `nix`, `curl`, `jq`, `nodejs_latest`, `python3`, and
`uv`, and prints the available `update.sh` scripts.

The flake's checks run on Linux. They include static network-filter checks and a
NixOS VM integration check covering allowlisted and denied hosts, `CONNECT`
ports, direct-access blocking, `NO_PROXY`, `environmentFile` with `HOME`/`PATH`,
the dynamic proxy port, `mountNixConf`, runtime read-write path scoping, and
host proxy cleanup. `harness-jail-fast-checks` aggregates the static checks.
On pull requests the workflow evaluates all checks and builds the fast checks;
the full suite including the NixOS VM check runs on pushes to `main` and manual
runs.

## License

MIT — see [LICENSE](./LICENSE).
