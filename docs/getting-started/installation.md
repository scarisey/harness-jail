# Installation

## 1. Add the flake input

Add the input to `devenv.yaml`:

```yaml
inputs:
  nixpkgs:
    url: github:cachix/devenv-nixpkgs/rolling
  harness-jail:
    url: github:scarisey/harness-jail
    flake: true
```

## 2. Configure your project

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

!!! warning "Writable project root"

    Because the project root is writable inside the sandbox, the agent can
    modify files that will later be executed **outside** the sandbox with your
    user privileges: `devenv.nix`, lockfiles, `.git/hooks`, build scripts,
    `Makefile`, and so on. Inspect `git diff` before running `devenv shell`,
    `git commit`, or project scripts outside the sandbox, and keep secrets
    outside writable project paths when possible.

Run the wrapper with:

```sh
devenv shell -- harness --version
```

The devenv harness module never starts a service; it only installs the wrapper
as a devenv script.

Next, generate a project from scratch with the [Copier template](copier.md), or
browse the complete [examples](examples.md).
