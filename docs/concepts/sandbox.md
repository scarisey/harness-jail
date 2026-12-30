# Sandbox

## Wrapper

The module builds a wrapper named `harness` (configurable with `wrapperName`).
Arguments passed to `harness` are forwarded to the configured `command` after
any `services.harness-jail.args`.

The wrapper is installed as a devenv script. It sources `environmentFile`
outside Bubblewrap, prepares the Nix access paths, and starts the sandboxed
command.

### Runtime read-write paths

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

## Home directory and state

`homeDir` is bind-mounted read-write at the same path inside the sandbox. When
the environment is cleared, `HOME` is set to this directory, so application
state stored there persists between runs. In devenv it defaults to `.home`
under the local project root.

The sandbox also gets a temporary writable `/tmp` (a tmpfs), discarded when the
sandbox exits, unless you mount a host path there. To use a different in-sandbox
home, set `services.harness-jail.environment.HOME` and make sure that directory
is reachable through `homeDir`, `readOnlyPaths`, or `readWritePaths`.

### Default mounts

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

## Environment variables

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

## Network

Network access is disabled by default. Allowlisting, the filtering proxy,
certificate handling, and the network audit log are covered in
[Network filtering](network-filter.md).

## Default tools

The sandbox includes a small set of common tools:

```text
bash coreutils gnugrep gnused gawk findutils diffutils gnutar gzip which git curl ripgrep
```

The devenv module additionally provides `nix` and `devenv` on `PATH`.

`/bin/sh` and `/usr/bin/env` are symlinked to Nix binaries. Apart from the
mounted files listed in [Default mounts](#default-mounts), no host `/usr`,
`/bin`, or `/etc` contents are exposed, and no setuid binaries are available.
