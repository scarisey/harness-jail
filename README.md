# harness-jail

**WORK IN PROGRESS**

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

- starts from an empty environment and does not mount the host home directory;
- sees the Nix store read-only and a throwaway `/tmp`;
- has no network access (host resolver, hosts, name-service, and OS metadata
  files are still mounted read-only);
- has a dedicated, persistent `homeDir` bind-mounted read-write;
- has read-only access to the host Nix daemon socket and, by default,
  `/etc/nix/nix.conf`;
- includes `nix` and `devenv` so `devenv shell` can run inside the sandbox.

Network access and extra host paths are opt-in.

## Requirements

- Linux (Bubblewrap is Linux-only).
- Nix with flakes enabled.
- devenv.
- A running Nix daemon if you want to use `devenv shell` inside the sandbox.

## Quick start

Add the input to `devenv.yaml`:

```yaml
inputs:
  nixpkgs:
    url: github:cachix/devenv-nixpkgs/rolling
  harness-jail:
    url: github:scarisey/harness-jail
    flake: true
```

Import and configure the module in `devenv.nix`:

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

> **Warning:** The project root is writable inside the sandbox, so the agent can
> modify files executed outside the sandbox (`devenv.nix`, lockfiles,
> `.git/hooks`, build scripts). Inspect `git diff` before running those outside
> the sandbox.

See [Installation](https://scarisey.github.io/harness-jail/getting-started/installation/)
for the full walkthrough.

## Copier template

The template creates a devenv project with `opencode` and `harness-jail`:

```sh
nix run github:scarisey/harness-jail#template-init -- my-agent
cd my-agent
devenv shell -- harness --version
```

See the [Copier template](https://scarisey.github.io/harness-jail/getting-started/copier/)
page for all invocation variants.

## Documentation

The full manual is at **<https://scarisey.github.io/harness-jail/>**:

- [Getting started](https://scarisey.github.io/harness-jail/getting-started/installation/) — installation, [Copier template](https://scarisey.github.io/harness-jail/getting-started/copier/), and [examples](https://scarisey.github.io/harness-jail/getting-started/examples/)
- [Concepts](https://scarisey.github.io/harness-jail/concepts/sandbox/) — the [sandbox](https://scarisey.github.io/harness-jail/concepts/sandbox/), [network filtering](https://scarisey.github.io/harness-jail/concepts/network-filter/), and running [devenv shell inside the sandbox](https://scarisey.github.io/harness-jail/concepts/devenv-shell/)
- [Recipes](https://scarisey.github.io/harness-jail/guides/recipes/) — secrets, project access, allowlists, custom tools, CA certificates
- [Reference](https://scarisey.github.io/harness-jail/reference/options/) — [module options](https://scarisey.github.io/harness-jail/reference/options/) and [packages/overlay](https://scarisey.github.io/harness-jail/reference/packages/)
- [Troubleshooting](https://scarisey.github.io/harness-jail/troubleshooting/)
- [Development](https://scarisey.github.io/harness-jail/development/)

## License

See [LICENSE](./LICENSE).
