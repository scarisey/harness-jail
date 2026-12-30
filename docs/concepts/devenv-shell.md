# Devshell inside the sandbox

The devenv module makes the `nix` and `devenv` CLIs available inside the
sandbox and mounts:

- `/nix/store` read-only;
- `/nix/var/nix/daemon-socket` read-only, when it exists;
- `/etc/nix/nix.conf` read-only, when it exists, unless
  `mountNixConf = false`. The host file can contain `access-tokens`; disabling
  it keeps `NIX_REMOTE` and `NIX_CONFIG` from the module, and additional
  settings can be passed through `environment.NIX_CONFIG`.

It also defaults `NIX_REMOTE` to `daemon` and enables flakes through
`NIX_CONFIG`, so the project can be evaluated from inside the jail:

```sh
cd /path/to/project
devenv shell -- harness
# then, inside the agent or a harness command:
devenv shell -- <command>
```

The outer `devenv shell` provides the harness script. The inner `devenv shell`
re-evaluates the project, using the writable project root for `.devenv` and the
persistent `homeDir` for Nix and devenv caches. The host environment of the
outer shell is not forwarded because `clearEnv` is true.

If a command needs network access during the inner `devenv shell` invocation,
enable networking as needed:

```nix
services.harness-jail.enableNetwork = true;
```

!!! warning "Security note: Nix daemon"

    The Nix daemon runs outside the Bubblewrap sandbox. Giving the sandbox
    access to its socket lets processes inside request arbitrary Nix builds and
    store operations. Fetches and builds performed by the daemon also do not go
    through `networkFilter`. Treat Nix daemon access as a deliberate privilege
    grant. If that level of access is not acceptable for a project, do not use
    this module's automatic Nix bindings for that project (or remove the
    daemon-socket bind from `modules/harness/sandbox.nix`).

!!! warning "Security note: project files"

    The writable project root is also a privilege boundary issue. Files changed
    by the agent, such as `devenv.nix`, lockfiles, `.git/hooks`, or build
    scripts, can execute outside the sandbox with your user privileges on the
    next `devenv shell`, `git commit`, or build. Inspect `git diff` before
    running those commands outside the sandbox.
