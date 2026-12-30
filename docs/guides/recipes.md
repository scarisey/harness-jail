# Recipes

## Load secrets from a file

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

## Give the agent access to a project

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

## Restrict network access to an allowlist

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

## Run a custom tool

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

## Use custom CA certificates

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

## Change the wrapper name

```nix
{
  services.harness-jail.wrapperName = "agent";
}
```

Then run `agent` instead of `harness`.

## Run `devenv shell` inside the sandbox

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
