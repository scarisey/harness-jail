{
  config,
  lib,
  pkgs,
}: let
  inherit (lib) literalExpression mkEnableOption mkOption types;
  defaults = (import ./defaults.nix {inherit lib pkgs;}).defaults;
in {
  services.harness-jail = {
    enable = mkEnableOption "Activate LLM harness sandboxing.";

    wrapperName = mkOption {
      type = types.strMatching "[A-Za-z0-9][A-Za-z0-9._-]*";
      default = defaults.wrapperName;
      description = "Name of the wrapper command installed on PATH.";
    };

    package = mkOption {
      type = types.package;
      description = "Nix package providing the CLI to wrap (for example pkgs.opencode).";
      example = literalExpression "pkgs.opencode";
    };

    command = mkOption {
      type = types.str;
      description = "Executable name or path to run inside the sandbox.";
      example = "opencode";
    };

    extraPackages = mkOption {
      type = types.listOf types.package;
      default = defaults.extraPackages;
      defaultText = literalExpression "[ bashNonInteractive coreutils gnugrep gnused gawk findutils diffutils gnutar gzip which git curl ripgrep ]";
      description = ''
        Tools made available on PATH inside the sandbox (from the read-only Nix store).
        The devenv module adds `nix` and `devenv` automatically so that
        `devenv shell` can be run inside the sandbox.
        /bin/sh and /usr/bin/env are provided as symlinks to Nix store binaries.
        No setuid binaries (sudo, su) or host /usr, /bin, /etc contents are exposed.
      '';
    };

    args = mkOption {
      type = types.listOf types.str;
      default = defaults.args;
      description = "Arguments passed to the executable.";
    };

    enableNetwork = mkOption {
      type = types.bool;
      default = defaults.enableNetwork;
      description = ''
        Enable network access. When `networkFilter.patterns` is non-empty,
        the sandbox does not share the host network namespace; instead it
        receives access only to the allowlisted hosts through a local proxy.
      '';
    };

    networkFilter.patterns = mkOption {
      type = types.listOf types.str;
      default = defaults.networkFilter.patterns;
      description = ''
        Allowlist of hostname glob patterns. Requires `enableNetwork = true`.
        Empty disables filtering.

        Squid normalizes destination hostnames to lowercase before matching, so
        write patterns in lowercase; a client that sends a mixed-case host still
        matches the lowercase pattern. Patterns are translated to anchored
        regular expressions and matched against the whole hostname. Supported
        glob syntax: `*`, `?`, `[abc]`, and `[!abc]`. `*.example.com` matches
        subdomains but not `example.com` itself; list both when needed.
        Patterns are limited to `A-Za-z0-9._-*?[]!` and 255 bytes; use punycode
        for internationalized names.

        The filter matches the name the client sends, not the resolved address.
        Use the same spelling as the client (normally lowercase without a
        trailing dot).

        The host-side proxy listens on a private loopback address without
        authentication. On a shared host, other local users can use it to reach
        allowlisted destinations.

        The sandbox is given no direct network route. Applications must honor
        the standard proxy environment variables (`HTTP_PROXY`, `HTTPS_PROXY`,
        `ALL_PROXY`, and their lowercase variants). The wrapper sets these
        variables after `environment` and `environmentFile`, so they cannot be
        redirected. Applications that ignore them fail closed. Only HTTP and
        HTTPS are proxied; QUIC/HTTP3 is unavailable. `CONNECT` is limited to
        `networkFilter.connectPorts` (default `[443]`), so raw TCP tunnelling
        to other ports is refused.
      '';
      example = literalExpression ''["api.openai.com" "*.openai.com"]'';
    };

    networkFilter.connectPorts = mkOption {
      type = types.listOf types.port;
      default = defaults.networkFilter.connectPorts;
      description = ''
        Destination ports allowed for HTTP `CONNECT` requests (HTTPS). A
        non-empty list is required; an empty list would allow every `CONNECT`
        port, so filtering refuses to start with one.

        This also bounds what an application can tunnel over `CONNECT` to an
        allowlisted host. Plain HTTP proxying is not affected by this list.
      '';
      example = literalExpression "[443]";
    };

    networkFilter.logFile = mkOption {
      type = types.nullOr types.str;
      default = defaults.networkFilter.logFile;
      description = ''
        Absolute host path to an opt-in JSON Lines audit log of network
        requests. `null` disables the log.

        Requires `enableNetwork = true` and non-empty
        `networkFilter.patterns` so that requests pass through the filtering
        proxy. The parent directory must already exist; the path must be
        absolute and contain no whitespace. Hardlinks to the log from other
        host paths are not detected; treat the host filesystem as trusted. Entries record
        `scheme://host:port`, the allow/deny decision, and a denial reason
        (`-` when allowed), never URL paths, queries, headers, or credentials.
        The log is managed and rotated by Squid, and masked from the sandbox
        when its path is visible inside it.
      '';
      example = "/var/log/harness-jail/audit.jsonl";
    };

    networkFilter.logMaxFiles = mkOption {
      type = types.int;
      default = defaults.networkFilter.logMaxFiles;
      defaultText = literalExpression "5";
      description = ''
        Number of rotated audit log generations Squid keeps, named
        `<logFile>.0` through `<logFile>.(N-1)`. `0` keeps only the active
        file and removes existing rotated generations at startup. The active
        file is rotated at the start of a session when non-empty. Validated
        when `logFile` is set.
      '';
    };

    networkFilter.noProxy = mkOption {
      type = types.listOf types.str;
      default = defaults.networkFilter.noProxy;
      description = ''
        Hosts that clients should reach directly, bypassing the allowlist
        proxy. The value is exported as `NO_PROXY`/`no_proxy` when network
        filtering is enabled; entries are only validated in that case.

        Loopback is excluded by default so applications that use a local HTTP
        service (for example a CLI talking to its own background service) keep
        working. Because the sandbox has its own network namespace, a bypassed
        loopback request reaches the sandbox's loopback, not the host's; host
        services should listen on a non-loopback address or run inside the
        sandbox.

        Set this to `[]` to force loopback through the proxy. That makes
        host-local services reachable (if `127.0.0.1` is allowlisted) but breaks
        clients that require a loopback exclusion.
      '';
      example = literalExpression ''["localhost" "127.0.0.1" "::1"]'';
    };

    readOnlyPaths = mkOption {
      type = types.listOf types.path;
      default = defaults.readOnlyPaths;
      description = "Host paths mounted read-only at the same path inside the sandbox.";
    };

    readWritePaths = mkOption {
      type = types.listOf types.path;
      default = defaults.readWritePaths;
      description = "Host paths mounted read-write at the same path inside the sandbox.";
    };

    clearEnv = mkOption {
      type = types.bool;
      default = defaults.clearEnv;
      description = "Discard the host environment before starting the sandbox.";
    };

    mountNixConf = mkOption {
      type = types.bool;
      default = defaults.mountNixConf;
      description = ''
        Mount the host `/etc/nix/nix.conf` read-only into the sandbox when it
        exists. The file configures the Nix client, but can also contain
        sensitive host settings such as `access-tokens`.

        Set this to `false` to avoid exposing it. The devenv module still sets
        `NIX_REMOTE` and `NIX_CONFIG` by default, so the daemon and flakes
        remain usable; pass any other required settings through
        `environment.NIX_CONFIG`.
      '';
      example = false;
    };

    environment = mkOption {
      type = types.attrsOf types.str;
      default = defaults.environment;
      description = "Environment variables set inside the sandbox. With clearEnv enabled, HOME defaults to homeDir unless overridden here.";
    };

    environmentFile = mkOption {
      type = types.nullOr types.str;
      default = defaults.environmentFile;
      description = ''
        Shell-compatible file of environment variables sourced by the wrapper
        and passed into the sandbox. With `clearEnv = true`, the file is
        sourced with `HOME` set to `homeDir`, a base `PATH` containing the
        wrapped package and `extraPackages`, and host `TERM`/`COLORTERM` seeded
        when set; other host environment variables are not available. The file
        may override `HOME`, `PATH`, `TERM`, and `COLORTERM`, but explicit
        `environment` values still win.

        The file is masked inside the sandbox so it cannot be read there, even
        if it lives under a mounted path. A symlink or copy under another
        mounted path can still expose it, so keep secrets outside writable
        mounts when possible.
      '';
    };

    homeDir = mkOption {
      type = types.path;
      default = config.devenv.root + "/.home";
      description = ''
        Dedicated persistent home directory for the sandboxed executable.
        Defaults to `.home` under the local devenv project root.
      '';
    };
  };
}
