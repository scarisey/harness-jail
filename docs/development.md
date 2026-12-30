# Development

On Linux, enter the default development shell with:

```sh
nix develop
```

It provides `opencode` inside the bubblewrapped `harness` wrapper, plus
development tools (`nix`, `devenv`, `bubblewrap`, `copier`, `alejandra`, `git`,
`curl`, `jq`, `openspec`, and `mkdocs` with Material). The repository is mounted
read-write in the sandbox; the sandbox home is the repository's `.home`
directory.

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

## Documentation

The manual lives under `docs/` and is built with MkDocs Material, pinned through
the flake:

```sh
# Preview locally
mkdocs serve

# Strict build; output in result/
nix build --impure --accept-flake-config .#docs
```

`mkdocs build --strict` runs in CI on pull requests and publishes to GitHub
Pages from `main`. Enable GitHub Pages once in the repository settings with
**Source: GitHub Actions**.
