# harness-jail

**Work in progress**

Run LLM coding agents inside a small, declarative
[Bubblewrap](https://github.com/containers/bubblewrap) sandbox, integrated with
[devenv](https://devenv.sh).

You bring the CLI — Copilot, opencode, or anything else — and the devenv module
builds a wrapper that runs it in a jail with only the files, environment, and
network access you allow.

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
  [Default mounts](concepts/sandbox.md#default-mounts));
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

Add the flake input to `devenv.yaml`:

```yaml
inputs:
  nixpkgs:
    url: github:cachix/devenv-nixpkgs/rolling
  harness-jail:
    url: github:scarisey/harness-jail
    flake: true
```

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

Run the wrapper:

```sh
devenv shell -- harness --version
```

See [Installation](getting-started/installation.md) for the full walkthrough,
including the warning about the writable project root, and
[Copier template](getting-started/copier.md) to generate a project from scratch.

## Documentation

| Section | What it covers |
| --- | --- |
| [Getting started](getting-started/installation.md) | Installation, Copier template, and complete examples. |
| [Concepts](concepts/sandbox.md) | Sandbox internals, network filtering, and running `devenv shell` inside the sandbox. |
| [Guides](guides/recipes.md) | Recipes for secrets, project access, allowlists, custom tools, and more. |
| [Reference](reference/options.md) | Module options and the `copilot` package/overlay. |
| [Troubleshooting](troubleshooting.md) | Common problems and fixes. |
| [Development](development.md) | Development shell, checks, and documentation workflow. |
