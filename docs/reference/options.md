# Module options

## `services.harness-jail`

Available as `devenvModules.harness-jail`.

| Option | Type | Default | Description |
| --- | --- | --- | --- |
| `enable` | bool | `false` | Enable the sandbox wrapper. |
| `wrapperName` | string matching `[A-Za-z0-9][A-Za-z0-9._-]*` | `"harness"` | Name of the installed wrapper command. |
| `package` | package | — | Package providing the CLI to wrap (for example `pkgs.opencode`). **Required.** |
| `command` | string | — | Executable name or path to run inside the sandbox. **Required.** |
| `extraPackages` | list of package | common tools + `nix` + `devenv` | Packages added to `PATH` inside the sandbox. |
| `args` | list of string | `[]` | Arguments prepended to the executable. |
| `enableNetwork` | bool | `false` | Share the host network namespace, or enable the allowlist proxy when `networkFilter.patterns` is set. |
| `networkFilter.patterns` | list of string | `[]` | Hostname allowlist globs translated to Squid regex ACLs; use lowercase because Squid normalizes hostnames. Requires `enableNetwork = true`; empty disables filtering. |
| `networkFilter.connectPorts` | list of port | `[443]` | Destination ports allowed for `CONNECT` (HTTPS). Must not be empty; an empty list would allow every `CONNECT` port, so filtering refuses to start. |
| `networkFilter.noProxy` | list of string | `["localhost" "127.0.0.1" "::1"]` | Hosts exported as `NO_PROXY`/`no_proxy` when filtering is enabled; empty forces everything through the proxy. Entries must not contain commas or whitespace when filtering is enabled. |
| `networkFilter.logFile` | string or null | `null` | Absolute host path for an opt-in JSON Lines network audit log. Requires `enableNetwork = true` and non-empty `networkFilter.patterns`; must not contain whitespace and its parent directory must exist. |
| `networkFilter.logMaxFiles` | integer ≥ 0 | `5` | Number of rotated audit log generations (`<logFile>.0`…`<logFile>.(N-1)`) to keep; `0` keeps only the active file. |
| `readOnlyPaths` | list of path | `[]` | Host paths mounted read-only at the same path. |
| `readWritePaths` | list of path | `[]` | Host paths mounted read-write at the same path. |
| `clearEnv` | bool | `true` | Discard the host environment. |
| `mountNixConf` | bool | `true` | Mount host `/etc/nix/nix.conf` read-only. It may contain tokens; set to `false` to omit it. |
| `environment` | attrs of string | `{}` | Environment variables set in the sandbox. With `clearEnv` enabled, `HOME` defaults to `homeDir` unless overridden here. |
| `environmentFile` | string or null | `null` | Runtime env file sourced with `HOME` and base `PATH` when `clearEnv = true`, then masked inside the sandbox. |
| `homeDir` | path | `<project>/.home` | Persistent home directory. Cannot be null. |
