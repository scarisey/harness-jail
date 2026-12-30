# Examples

The [`example/`](https://github.com/scarisey/harness-jail/tree/main/example)
directory contains complete setups:

| Example | Demonstrates |
| --- | --- |
| [`devenv-copilot`](https://github.com/scarisey/harness-jail/tree/main/example/devenv-copilot) | Copilot CLI with a secret env file stored outside the project root and the project mounted read-write. |
| [`devenv-opencode-simple`](https://github.com/scarisey/harness-jail/tree/main/example/devenv-opencode-simple) | Minimal opencode setup with `devenv shell`. |

The `devenv-copilot` example reads its secret from SecretSpec, which can ask for
the value on the first `devenv shell` prompt. Keeping the secret outside the
project means the sandbox cannot read it, even though the project is mounted
read-write. Both examples import the module through the flake input declared
in `devenv.yaml`.
