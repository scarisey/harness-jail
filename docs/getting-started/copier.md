# Copier template

The [`templates/devenv-opencode`](https://github.com/scarisey/harness-jail/tree/main/templates/devenv-opencode)
template creates a devenv project with `opencode` and `harness-jail`.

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
