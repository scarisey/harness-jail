# Proposal

## Why

The `example/` directory only shows Copilot and opencode setups. Users of Claude Code and OpenAI Codex (the ChatGPT coding CLI) have no runnable starting point, so they must work out on their own how to configure the sandbox, handle Claude Code's unfree package, and persist an interactive login inside the jail.

## What Changes

- Add `example/devenv-claude/`: a minimal devenv project that runs `pkgs.claude-code` (`claude`) through `harness-jail` with `allow_unfree = true`, unrestricted network access, `clearEnv = true`, and a persistent `.home` directory.
- Add `example/devenv-codex/`: a matching minimal project for `pkgs.codex` (`codex`) with the same sandbox settings, without an unfree flag.
- Both examples rely on each CLI's interactive login flow, stored under the persistent sandbox home; neither includes an API-key/SecretSpec recipe or a network allowlist.
- Update `docs/getting-started/examples.md` to list the two new examples and note that the interactive browser login requires the example's unfiltered `enableNetwork = true` (shared host loopback) and a browser opened on the host.

## Capabilities

### New Capabilities

None. This change only adds example projects and documentation; it does not change module or sandbox behavior. The change opts out of specs via `skip_specs: true`.

### Modified Capabilities

None.

## Impact

- New: `example/devenv-claude/` (`devenv.nix`, `devenv.yaml`, `.gitignore`, `.home/.gitkeep`)
- New: `example/devenv-codex/` (`devenv.nix`, `devenv.yaml`, `.gitignore`, `.home/.gitkeep`)
- Modified: `docs/getting-started/examples.md`
- No changes to `nix/modules/harness/`, `nix/packages/`, `flake.nix`, or Copier templates.
