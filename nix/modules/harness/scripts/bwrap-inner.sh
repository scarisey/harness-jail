set -eo pipefail

sandbox_home=@SANDBOX_HOME@
@RUNTIME_PATHS_DECL@
unset HARNESS_JAIL_RUNTIME_READ_WRITE_PATHS
@PROXY_ENV_DECL@
# Keep internal paths out of reach of environmentFile.
readonly @READONLY_VARS@

@CLEAR_ENV_HOME@

@HOST_TERMINAL_ENV@

@ENV_FILE_SOURCE@

@UNSET_CLEAR_ENV@

bwrap_args=(@PREFIX_ARGS@)
# Interactive TUIs need the caller's controlling terminal for SIGWINCH and
# /dev/tty. Detach non-interactive runs from the terminal instead.
if [ ! -t 0 ] || [ ! -t 1 ]; then
  bwrap_args+=(--new-session)
fi
@PROXY_RUN_ARGS@
@RUNTIME_BIND_LOOP@
@HOME_SETENV@
bwrap_args+=(@DEFAULT_ENV_ARGS@)
@INHERITED_ENV@
bwrap_args+=(@CONFIG_ENV_ARGS@)
@PROXY_ENV_ARGS@
bwrap_args+=(@SUFFIX_ARGS@)
bwrap_args+=(@MASK_ARGS@)
@RUNTIME_MASK_LOOP@
bwrap_args+=(@COMMAND_ARGS@)

exec @BWRAP@ "${bwrap_args[@]}"
