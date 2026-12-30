# Examples

The [`examples/`](https://github.com/scarisey/harness-jail/tree/main/examples)
directory contains complete setups:

| Example | Demonstrates |
| --- | --- |
| [`devenv-claude`](https://github.com/scarisey/harness-jail/tree/main/examples/devenv-claude) | Claude Code with [interactive login](#interactive-login) persisted in `.home`; requires the unfree `claude-code` package (`allow_unfree = true`). |
| [`devenv-codex`](https://github.com/scarisey/harness-jail/tree/main/examples/devenv-codex) | OpenAI Codex with [interactive login](#interactive-login) persisted in `.home`. |
| [`devenv-copilot`](https://github.com/scarisey/harness-jail/tree/main/examples/devenv-copilot) | Copilot CLI with a secret env file stored outside the project root and the project mounted read-write. |
| [`devenv-opencode-simple`](https://github.com/scarisey/harness-jail/tree/main/examples/devenv-opencode-simple) | Minimal opencode setup with `devenv shell`. |

The `devenv-copilot` example reads its secret from SecretSpec, which can ask for
the value on the first `devenv shell` prompt. Keeping the secret outside the
project means the sandbox cannot read it, even though the project is mounted
read-write. All examples import the module through the flake input declared
in `devenv.yaml`.

## Interactive login

The `devenv-claude` and `devenv-codex` examples rely on each CLI's interactive
login flow and persist the credentials in the example's `.home` directory. The
CLI prints a login URL; open it in a browser on the host and complete the flow
there. The sandbox cannot launch a host browser.

The login callback works because these examples set `enableNetwork = true`
without `networkFilter.patterns`, so the sandbox shares the host loopback. If
you add network filter patterns, the sandbox gets its own network namespace and
the host browser can no longer reach the CLI's loopback callback; log in without
filtering or use an API-key setup instead.
