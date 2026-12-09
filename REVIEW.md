## Code review: `feat/allowList` (`f164096`)

**Verdict:** the design is sound and the feature works. The Unix-socket boundary, fail-closed defaults, proxy-env precedence, and the VM test are all good. I would fix the issues below before merging, mainly the `CONNECT` port scope and the forced-empty `NO_PROXY`, which affects the documented opencode/litellm recipe.

> **Current status (HEAD `9ba14a1`):** see "Status of fixes" below. High #1–#2 and medium #3–#8 are fixed; #9 and #10 remain to be addressed; #11 is documented.

### Verification performed

- Built and ran `checks.x86_64-linux.nixos-harness-network-filter` under TCG (KVM unavailable): **passed** — allowed host, wildcard subdomain, denied host, mixed-case denial, and direct-connection failure.
- Built `checks.x86_64-linux.harness-network-filter-glob`: **passed**.
- Ran the Alejandra formatter check on all 5 changed Nix files: **passed**.
- Checked tinyproxy 1.11.3 source: `FilterType fnmatch` is case-sensitive regardless of `FilterCaseSensitive`, matching is host-only with `FilterURLs Off`, absent `ConnectPort` allows **all** CONNECT ports, and denied requests are logged at `LOG_NOTICE`.

---

## Status of fixes (HEAD `9ba14a1`)

This review was based on `f164096`. The fixes were split into separate commits; this section reflects the current state of the branch.

| Item | Status |
| --- | --- |
| High #1 | Fixed in `4d9665c`: `networkFilter.connectPorts` option (default `[443]`), `ConnectPort` configuration, and updated docs. |
| High #2 | Fixed in `b6f9e8a`: configurable `networkFilter.noProxy`, default `localhost,127.0.0.1,::1`, documented loopback trade-off, and the real integration test in `9ba14a1`. |
| Medium #3 | Fixed in `d40ec3f`: host processes launched with `env -i` and a minimal `PATH`. |
| Medium #4 | Fixed in `d7814d7`: process-group termination, `KILL` fallback, supervised relay, and documentation of orphans after `SIGKILL`. |
| Medium #5 | Fixed in `dc09209`: readiness verified end to end (Unix socket, bridge, tinyproxy) on both sides. |
| Medium #6 | Fixed in `7fede4e`: only `proxy.sock` is mounted into the sandbox. |
| Medium #7 | Fixed in `21deab4`: `LogLevel Warning`, denying-request logging removed. |
| Medium #8 | Fixed in `15c8091`: conservative character set and 255-byte limit. |
| Medium #9 | **Not fixed**: matching remains case-sensitive `fnmatch`. The behavior and warning are explicit in `options.nix` and the README, but no code changed. |
| Medium #10 | **Not fixed**: `localPort = 8888` is still hard-coded and host-address selection has no retry. |
| Medium #11 | Documented in `276f00d`: local proxy exposure on a shared host. Code unchanged. |

### Low / nits

Already addressed:

- Documentation of the `${XDG_RUNTIME_DIR:-/tmp}` directory and orphaned `tinyproxy`/`socat` processes after `SIGKILL` (`d7814d7`).
- The SSH/raw-TCP claim fixed in the README and `options.nix` (with #1).
- DNS-rebinding and private/link-local address warning added (`15c8091`).

Still open:

- The "Set `enableNetwork = true` to share the host network namespace" wording is not rephrased.
- No support or documentation for a corporate/upstream proxy (`Upstream`).
- No explicit `User`/`Group` for tinyproxy when the wrapper runs as root.
- `modules/harness/sandbox.nix`: `wait` followed by `exit $?` is still dead code under `set -e`.
- No caveat that `ALL_PROXY` is a SOCKS proxy for some tools.
- The `mktemp` fallback does not check that `XDG_RUNTIME_DIR` is writable.
- `harness-network-filter-glob` only tests serialization, not `fnmatch` semantics.
- The daemon restarts every 5 s without a limit.

### Test gaps

Item 1 (real integration) is covered by `9ba14a1`: the `nixos-harness-network-filter-opencode` check runs the real `pkgs.opencode` against a host-local OpenAI-compatible service, asserts that direct access fails and proxied access succeeds, and validates the default loopback `NO_PROXY` with `--standalone`.

Items 2 to 9 remain open (runtime environment-variable precedence, CONNECT/HTTPS path, cleanup, `fnmatch` semantics, daemon/Home Manager modes, mixed-case robustness, direct-network assertion). The existing static checks already cover part of item 5 (pattern validation) and `noProxy` serialization.

---

## High

### 1. `CONNECT` is allowed to every port, contradicting the docs

`modules/harness/network-filter.nix:75-89` configures no `ConnectPort`. In tinyproxy 1.11.3, `connect-ports.c` returns "allowed" when no `ConnectPort` is configured:

```c
/* The absence of ConnectPort options ... means that all ports are allowed for CONNECT. */
if (!connect_ports) return 1;
```

So a sandboxed client can `CONNECT` to any TCP port on an allowlisted host. That means SSH, SMTP, Redis, DNS-over-TCP, etc. are reachable if the client implements `CONNECT` — not "unavailable" as claimed in:

- `README.md:292-296`
- `README.md:593-597`
- `modules/harness/options.nix:98-100`

**Recommendation:** add `ConnectPort 443` (ideally an option `networkFilter.connectPorts`), and update the docs. Add a test using `curl --proxytunnel` to a non-443 port to lock the intended behavior.

### 2. Forced empty `NO_PROXY` can break the primary harness and makes the `127.0.0.1` recipe unreliable

`network-filter.nix:59-60` forces `NO_PROXY=""` / `no_proxy=""`, and `sandbox.nix:154-158` applies them last, so users cannot override them.

Two problems:

- OpenCode's own documentation requires `NO_PROXY=localhost,127.0.0.1,::1` because the CLI talks to its background service over local HTTP. Forcing an empty `NO_PROXY` can route that localhost traffic to the host proxy, where the service does not exist. The README recipe at `README.md:574-597` combines opencode with `"127.0.0.1"` in the allowlist, so the documented setup is at risk.
- Go's `net/http.ProxyFromEnvironment` **always** bypasses loopback regardless of `NO_PROXY`, so `README.md:298-300` ("allowlisting `127.0.0.1` makes every host-local port reachable through the proxy") is not true for Go clients. Loopback bypass behavior is client-specific.

There is also no single environment that can both proxy host loopback (for a host-local LiteLLM) and bypass sandbox loopback (for opencode's local service); both are `127.0.0.1`, and `NO_PROXY` cannot reliably distinguish them by port.

**Recommendation:** make `NO_PROXY`/`no_proxy` configurable (`networkFilter.noProxy`) rather than hardcoded, choose a documented default, and add an integration test with the real `pkgs.opencode` plus a host-local LiteLLM. At minimum, document the trade-off and qualify the loopback claims. Also add `"localhost"` to the example if `127.0.0.1` is meant to be usable.

---

## Medium

### 3. Host proxy inherits the caller's full environment

`network-filter.nix:91-99` launches `tinyproxy` and `socat` directly from the user's shell environment. Since these are network-facing host processes, they inherit `LD_PRELOAD`, `LD_LIBRARY_PATH`, `SOCAT_*`, `TMPDIR`, etc. This is the user's own environment, so it is not a sandbox escape, but it is avoidable attack surface for a security-focused module.

**Recommendation:** launch both with a minimal environment, e.g. `env -i PATH=... tinyproxy ...` and `env -i PATH=... socat ...`.

### 4. Cleanup is incomplete on abnormal termination

`network-filter.nix:125-144` only cleans up on `EXIT`/`INT`/`TERM`. On `SIGKILL`, the host `socat` and `tinyproxy` processes survive, and the README only warns about the stale directory (`README.md:704-708`). Additional details:

- `kill` uses `TERM` with no `KILL` fallback; a wedged proxy can make `wait` hang.
- The bridge `socat` is started with `fork`, so killing only the parent does not necessarily kill per-connection children.
- In `sandbox.nix:179`, the `TERM`/`INT` trap is replaced after startup; `EXIT` still cleans up, but the split is fragile.
- In `network-filter.nix:148-155`, the in-sandbox relay `socat` is a background child of the process that is later `exec`-ed. A wrapped command that calls `wait` will wait for that long-lived relay forever. Detach it (`setsid`, `disown`, or double-fork) or make it clearly part of the process lifecycle.

**Recommendation:** kill the process group, add a `KILL` fallback, detach the relay `socat`, and document that `SIGKILL` leaves host proxy processes behind. For the systemd daemon path, `KillMode=control-group` covers this, but interactive/devenv use does not.

### 5. Readiness checks do not validate the full chain

`network-filter.nix:101-122` probes `tinyproxy` directly and checks that `proxy.sock` exists, but never exercises the Unix socket/bridge. `relayScript` (`157-173`) only checks that its own TCP listener is up; it does not verify the `UNIX-CONNECT` path. A broken bind mount or dead bridge therefore passes startup and fails later with a generic connection error.

**Recommendation:** after starting both sides, perform one end-to-end request through the socket (for example a request to a sentinel host that must return `403`), or at least connect through the bridge in the readiness loop.

### 6. The whole proxy directory is mounted into the sandbox

`sandbox.nix:139` does `--ro-bind "$proxy_dir" /run/harness-jail`, exposing `tinyproxy.conf`, `tinyproxy.log`, `bridge.log`, and the PID file to the sandbox. The sandbox only needs `proxy.sock`. This leaks the allowlist and proxy internals and gives the sandbox read access to logs it can influence.

**Recommendation:** create a dedicated subdirectory for the socket and bind only that, or bind only `proxy.sock` into `/run/harness-jail`.

### 7. Denied-request logging at `LogLevel Notice` can grow without bound

`network-filter.nix:83` sets `LogLevel Notice`, and tinyproxy logs every denied request at `LOG_NOTICE` (`reqs.c:488`). A harness that repeatedly hits denied hosts can fill the disk for the lifetime of the session, and `bridge.log` is also uncapped.

**Recommendation:** use `LogLevel Warning` (which suppresses the denial notice), cap/rotate the file, or log to `/dev/null` and rely on the exit status. If denial observability matters, rate-limit or send to the journal.

### 8. Pattern validation is incomplete

`network-filter.nix:32-37` rejects empty strings and whitespace/`#`, but:

- `\v` and `\f` are not rejected, despite the message saying "whitespace".
- There is no length limit. tinyproxy reads filter lines into a fixed 512-byte buffer, so a very long pattern is silently truncated — usually fail-closed, but hard to diagnose and not obviously safe.
- `#` is rejected anywhere, although tinyproxy only treats it as a comment at the start of a line. That is stricter than necessary but harmless.

**Recommendation:** validate against a conservative hostname-glob charset and a maximum byte length, and mention the canonicalization caveats (trailing dot, IDN/punycode).

### 9. Case-sensitive matching is a documented footgun

`FilterType fnmatch` is case-sensitive and ignores `FilterCaseSensitive` (confirmed in `filter.c`). The docs are honest about it, and fail-closed is correct, but DNS is case-insensitive, so a legitimate client sending `API.example.com` is denied. That is surprising for a host allowlist.

**Recommendation:** either keep `fnmatch` and explicitly set `FilterCaseSensitive Yes` to document intent, or switch to `FilterType ere` with `FilterCaseSensitive No` (converting globs to regex in Nix). If you keep the current behavior, consider a stronger warning in the option description and README.

### 10. Fixed port `8888` and random host address have no retry

`network-filter.nix:15` hardcodes `8888` on both the sandbox and host sides. Inside the sandbox, a wrapped service that wants to listen on `8888` conflicts with the relay; on the host, a collision with another harness run's random `127/8` address causes startup failure with no retry. Modern clients may also be surprised by the fixed port.

**Recommendation:** make the port configurable (or pick an ephemeral sandbox port), and retry host address binding a few times before failing.

### 11. The proxy is a local open proxy (allowlisted destinations only)

`Allow 127.0.0.1` (`network-filter.nix:80`) accepts any local process. The random `127/8` address is scannable by other local users, and there is no authentication. On a single-user machine this is low risk, but on a shared host it lets another user use the allowlist proxy (and, if `127.0.0.1` is allowlisted, reach host-local services).

**Recommendation:** either document this, or add an optional `BasicAuth` with a per-run credential embedded in the proxy URL, or bind the host side to a Unix socket only.

---

## Low / nits

- `README.md:704-708`: the stale directory may be under `${XDG_RUNTIME_DIR}`, not only `/tmp`; also mention orphaned host `socat`/`tinyproxy` processes after `SIGKILL`.
- `README.md:247-248`: "Set `enableNetwork = true` to share the host network namespace" is contradicted three lines later when patterns are set; rephrase to "enable network access".
- `README.md:292-296` / `options.nix:98-100`: fix the SSH/raw-TCP claim (see High #1).
- Add a DNS-rebinding/private-IP warning: the filter matches names, not resolved addresses, so an allowlisted hostname resolving to `169.254.169.254`, `10/8`, `127/8`, etc. can reach internal services.
- Corporate/upstream proxy users: the generated `tinyproxy` does not honor the host's `HTTP_PROXY`; add `Upstream` support or document that filtering bypasses the corporate proxy.
- If the wrapper can be run as root, set an explicit `User`/`Group` for tinyproxy or refuse root; `socat` will otherwise run as root too.
- `sandbox.nix:180-181`: with `set -e`, a failing `wait` exits before `exit $?`; harmless, but `exit $?` is effectively dead code.
- `ALL_PROXY=http://...` is valid for curl/Bun, but some tools assume `ALL_PROXY` is SOCKS; the docs could mention `HTTP_PROXY` is the canonical one.
- `mktemp` fallback (`network-filter.nix:67-71`) checks that `XDG_RUNTIME_DIR` exists but not that it is writable; the failure message is just `mktemp`'s.
- The `harness-network-filter-glob` check (`flake.nix:103-106`) only compares file serialization, not `fnmatch` semantics; the name suggests more than it tests. Rename it or add real matching cases.
- Commit message says "whitelisting"; the code/docs consistently use "allowlist".
- The daemon service (`nixos.nix:64`) restarts every 5s on proxy startup failure; consider rate-limiting or surfacing a clear error.

---

## Test gaps

The new VM test is a good functional baseline. I would add:

1. **Real integration:** `pkgs.opencode` + a host-local LiteLLM/service through the filter. This is the most important one because it would catch the `NO_PROXY`/loopback issue.
2. **Env precedence:** set `environment.HTTP_PROXY = "http://127.0.0.1:9"` and/or put it in `environmentFile`, then assert allowed hosts still work (proves "applied last").
3. **CONNECT/HTTPS path:** `curl --proxytunnel` or an HTTPS server; also assert the intended behavior for a non-443 CONNECT port.
4. **Cleanup:** after `harness` exits, assert no `harness-jail-proxy.*` directory and no leftover `tinyproxy`/`socat` processes.
5. **Eval failures:** `networkFilter.patterns` with `enableNetwork = false`; empty/whitespace/`#`/overlong patterns.
6. **`fnmatch` semantics:** actual matching for `?`, `[abc]`, `[!abc]`, not just the serialized filter file.
7. **Daemon and Home Manager modes:** the current test uses `daemon = false`; the systemd/NixOS daemon path (different user, `XDG_RUNTIME_DIR`) and Home Manager user service are untested with filtering.
8. **Case test robustness:** the mixed-case assertion depends on curl preserving the request-line case. It works with current curl, but a raw request (bash `/dev/tcp` or `socat`) would make the test deterministic.
9. **Direct-network assertion:** current test is decent; consider also checking there is no route/DNS rather than relying only on a refused local port.

---

## What is good

- The sandbox keeps its isolated network namespace; the Unix socket is the single egress path. That is the right architecture.
- Fail-closed behavior is consistent: `FilterDefaultDeny Yes`, proxy startup failure aborts, and apps that ignore proxy vars have no route.
- Proxy variables are applied last, after `environment` and `environmentFile`, so they cannot be redirected.
- Pattern validation rejects the main injection vector (`\n`, `\r`, `#`), and empty patterns are rejected.
- The docs are detailed and the VM test covers the main happy/deny paths.
- Formatting passes.

**Suggested merge blockers:** High #1 and #2, plus the cleanup/readiness items if this is meant to be relied on as a security boundary. The rest can be follow-ups.
