# Tasks

## 1. Claude Code example

- [x] 1.1 Create `example/devenv-claude/` with `devenv.nix`, `devenv.yaml` (`allow_unfree = true`, `harness-jail` input at `../../.`), `.gitignore` matching the other examples, and `.home/.gitkeep`; configure `services.harness-jail` with `package = pkgs.claude-code`, `command = "claude"`, `enableNetwork = true`, `clearEnv = true`, and `homeDir = ./.home`, and list `pkgs.claude-code` in `packages`. Verify with `nix-instantiate --parse example/devenv-claude/devenv.nix` and `(cd example/devenv-claude && devenv shell -- harness --version)` showing the Claude Code version.
- [x] 1.2 Add a `devenv-claude` row to the examples table in `docs/getting-started/examples.md` describing interactive login persisted in `.home` and the unfree package requirement, and add a note that browser login needs the host browser and works with the example's unfiltered `enableNetwork = true` (shared host loopback). Verify with `nix build .#docs`.

## 2. OpenAI Codex example

- [x] 2.1 Create `example/devenv-codex/` with `devenv.nix`, `devenv.yaml` (`harness-jail` input at `../../.`, no unfree flag), `.gitignore` matching the other examples, and `.home/.gitkeep`; configure `services.harness-jail` with `package = pkgs.codex`, `command = "codex"`, `enableNetwork = true`, `clearEnv = true`, and `homeDir = ./.home`, and list `pkgs.codex` in `packages`. Verify with `nix-instantiate --parse example/devenv-codex/devenv.nix` and `(cd example/devenv-codex && devenv shell -- harness --version)` showing the Codex version.
- [x] 2.2 Add a `devenv-codex` row to the examples table in `docs/getting-started/examples.md` describing interactive login persisted in `.home`; verify the cross-reference to the login note reads correctly and run `nix build .#docs`.

## 3. Integration checks

- [x] 3.1 Verify both new example directories contain only the expected files, `git diff --check` is clean, `nix fmt -- --check .` passes, and `nix build .#docs` succeeds with the updated examples page; confirm no changes were made to `nix/`, `flake.nix`, or `templates/`.

## Workflow follow-up

- Archive this change after review and any manual verification of the two interactive login flows.
