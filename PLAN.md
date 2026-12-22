# Remaining review fixes

Decisions taken:

- Keep `HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS` for the development shell, but scope it to wrappers that explicitly opt in and document it.
- On pull requests, run the fast static checks (plus evaluation); run the full NixOS VM check on pushes to `main` and manual runs.

## 1. Scope and document `HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS` (#9)

- Add `allowRuntimeReadWritePaths ? false` to `sandbox.mkBwrapCommand`.
- Only pass, read, and bind `HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS` when enabled; always unset it before launching the sandbox so it cannot leak with `clearEnv = false`.
- Enable it only in the development shell wrapper, passing `$PWD` explicitly at invocation instead of exporting the variable in `shellHook`.
- Leave regular devenv wrappers ignoring/unsetting an inherited value.
- Document the variable in `README.md` as a development-shell mechanism and caller-side trust boundary.
- Add a static check and a VM integration check for the enabled and ignored cases.

## 2. Minor correctness and documentation fixes

- Remove the dead `exit $?` after `wait "$harness_pid"` in proxy mode and clarify signal forwarding/cleanup.
- Validate `networkFilter.noProxy` only when network filtering is enabled; add an eval check for invalid values when filtering is disabled.
- Add the missing explanation above `dontAutoPatchelf = true` in the Copilot package and align the install-phase comment.
- Migrate `nix hash to-sri` to `nix hash convert --hash-algo sha256 --to sri` in `nix/packages/copilot/update.sh`.
- Document that all `*_PROXY` variables, including `ALL_PROXY`, use an HTTP proxy URL and that `bridge.log` is not size-capped.

## 3. Reduce maintenance drift

- Extract shared defaults into `nix/modules/harness/defaults.nix` and use them from `options.nix`, `devenv.nix`, and `devshells.nix`.
- Clarify the redundant `opencode` package in the opencode example and harmonize both examples to import the module through the flake input.

## 4. CI

- Add an aggregate `harness-jail-fast-checks` check containing the static checks.
- On pull requests: evaluate all checks (`nix flake check --no-build`) and build `harness-jail-fast-checks`.
- On pushes and manual runs: keep running the full `nix flake check`, including the NixOS VM integration check.
- Update the README development/CI paragraph.

## Verification

- `nix fmt -- --check .`
- `nix flake check --impure --accept-flake-config --no-build`
- Build the fast checks and run the VM integration check.
- Leave the pre-existing local `flake.lock` modification untouched.
