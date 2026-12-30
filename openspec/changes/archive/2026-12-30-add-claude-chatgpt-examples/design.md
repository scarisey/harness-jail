# Design

## Context

See `proposal.md` for motivation. The existing examples under `example/` are self-contained devenv projects that demonstrate different harness configurations: `devenv-copilot` uses a custom packaged CLI, SecretSpec, and an `environmentFile`, while `devenv-opencode-simple` is a minimal setup using `pkgs.opencode` with network access and a persistent `.home`.

nixpkgs provides both target CLIs:

- `pkgs.claude-code` — `mainProgram = "claude"`, unfree license.
- `pkgs.codex` — `mainProgram = "codex"`, Apache-2.0.

With `enableNetwork = true` and no `networkFilter.patterns`, the wrapper passes `--share-net` to Bubblewrap, so the sandbox shares the host network namespace and loopback. When `networkFilter.patterns` is non-empty, the sandbox gets a separate network namespace and only a host-side proxy endpoint; a host browser cannot reach a loopback callback server inside the sandbox.

## Goals / Non-Goals

**Goals:**

- Provide copy-pasteable minimal examples for Claude Code and OpenAI Codex with interactive login state persisted in `.home`.
- Keep the examples consistent with the current `harness-jail` input naming used by the Copier template and docs.
- Document the login/network caveat in the examples page.

**Non-Goals:**

- Adding Copier templates for either CLI.
- Demonstrating API-key, `environmentFile`, SecretSpec, or network allowlist setups.
- Changing the module, sandbox, packages, or flake outputs.

## Decisions

- **Use nixpkgs packages directly.** Set `package = pkgs.claude-code` / `package = pkgs.codex` instead of adding repository packages like `copilot`. Both are available in nixpkgs; this keeps the examples small and avoids maintaining upstream download hashes. Claude Code requires `allow_unfree = true` in its `devenv.yaml`; Codex does not.
- **Use the `harness-jail` input name and local path.** Both new `devenv.yaml` files declare `harness-jail` with `url: ../../.` and `flake: true`, matching the documented input name and working from a local checkout. The older `harness-flake` name in existing examples is not copied.
- **Keep networking unfiltered for interactive login.** Set `enableNetwork = true` without `networkFilter.patterns` so the CLI's loopback OAuth callback is reachable from a browser on the host. A filtered setup would need a separate login workaround and is out of scope for these minimal examples.
- **Persist login in `.home`.** Use `clearEnv = true` and `homeDir = ./.home`, with `.home/.gitkeep` tracked and `.home/*` ignored, matching existing examples. No `environmentFile` or secrets are configured.
- **Document the host-browser handoff.** The docs page will note that the CLI prints a URL to open in the host browser and that the callback works because the example shares the host loopback.

## Risks / Trade-offs

- **Login callback fails if users add network filters** → Document that these examples rely on unfiltered `enableNetwork = true`; keep the caveat next to the examples table.
- **CLI login flows and flags change upstream** → Keep the examples minimal with no CLI arguments; only `package`, `command`, and sandbox options are configured.
- **Host browser cannot be launched inside the sandbox** → Rely on the CLIs' printed login URL and manual open/paste flow on the host, and state this in the docs.
- **`claude-code` is unfree** → Set `allow_unfree = true` in `example/devenv-claude/devenv.yaml` and mention it in the docs row/description.
