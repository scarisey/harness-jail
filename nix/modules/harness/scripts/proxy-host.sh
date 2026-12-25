# shellcheck shell=bash

die() {
  printf 'harness-jail: %s\n' "$*" >&2
  exit 1
}

stop_proxy_process() {
  local pid="${1:-}"
  [ -n "$pid" ] || return 0

  # The processes were started with setsid, so the PID is also the
  # process-group ID and this also reaches forked children.
  kill -TERM -- "-$pid" 2>/dev/null \
    || kill -TERM "$pid" 2>/dev/null || true
  sleep 0.2
  kill -KILL -- "-$pid" 2>/dev/null \
    || kill -KILL "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

read_pid() {
  local file="${1:-}"
  if [ -n "$file" ] && [ -f "$file" ]; then
    cat "$file"
  fi
}

squid_launch_pid() {
  local state_dir="$1"
  local pid
  pid="$(read_pid "$state_dir/squid.launch.pid")"
  if [ -z "$pid" ]; then
    pid="$(read_pid "$state_dir/squid.pid")"
  fi
  printf '%s\n' "$pid"
}

preflight() {
  local audit_log="${1:-}"
  local audit_max_files="${2:-}"

  case "$audit_log" in
    /*) ;;
    *)
      echo "harness-jail: audit log path must be absolute" >&2
      exit 1
      ;;
  esac
  if [ "$audit_log" = "/" ]; then
    echo "harness-jail: audit log path must not be the root directory" >&2
    exit 1
  fi
  local audit_parent
  audit_parent="$(dirname "$audit_log")"
  if [ ! -d "$audit_parent" ] || [ ! -w "$audit_parent" ] || [ ! -x "$audit_parent" ]; then
    echo "harness-jail: audit log directory does not exist or is not writable: $audit_parent" >&2
    exit 1
  fi
  if [ -L "$audit_log" ] || { [ -e "$audit_log" ] && [ ! -f "$audit_log" ]; }; then
    echo "harness-jail: audit log path is not a regular file: $audit_log" >&2
    exit 1
  fi
  umask 077
  if [ ! -e "$audit_log" ]; then
    if ! : >>"$audit_log"; then
      echo "harness-jail: cannot create audit log: $audit_log" >&2
      exit 1
    fi
  fi
  if ! chmod 0600 "$audit_log"; then
    echo "harness-jail: cannot set permissions on audit log: $audit_log" >&2
    exit 1
  fi
  local audit_base
  audit_base="$(basename "$audit_log")"
  local candidate suffix
  for candidate in "$audit_parent/$audit_base".[0-9]*; do
    if [ ! -e "$candidate" ] && [ ! -L "$candidate" ]; then
      continue
    fi
    suffix="${candidate##*.}"
    case "$suffix" in
      ""|*[!0-9]*) continue ;;
    esac
    if [ -L "$candidate" ] || [ ! -f "$candidate" ]; then
      echo "harness-jail: audit log generation is not a regular file: $candidate" >&2
      exit 1
    fi
    if (( 10#$suffix >= audit_max_files )); then
      if ! rm -f -- "$candidate"; then
        echo "harness-jail: cannot remove obsolete audit log generation: $candidate" >&2
        exit 1
      fi
    else
      if ! chmod 0600 "$candidate"; then
        echo "harness-jail: cannot set permissions on audit log generation: $candidate" >&2
        exit 1
      fi
    fi
  done
}

rotate_audit_log() {
  local state_dir="$1"
  local log_file="$2"
  local max_files="$3"
  local conf="$state_dir/squid.conf"

  if [ "$max_files" -le 0 ] || [ ! -s "$log_file" ]; then
    return 0
  fi

  if ! env -i PATH="$PATH" HOME="$state_dir" TMPDIR="$state_dir" \
    squid -f "$conf" -k rotate >"$state_dir/rotate.log" 2>&1; then
    echo "harness-jail: failed to rotate audit log" >&2
    return 1
  fi

  local rotated=0
  local squid_pid
  for _ in {1..100}; do
    if [ -f "$log_file" ] && [ ! -s "$log_file" ]; then
      rotated=1
      break
    fi
    squid_pid="$(squid_launch_pid "$state_dir")"
    if [ -n "$squid_pid" ] && ! kill -0 "$squid_pid" 2>/dev/null; then
      break
    fi
    sleep 0.05
  done
  if [ "$rotated" != "1" ]; then
    echo "harness-jail: audit log rotation did not complete during startup" >&2
    return 1
  fi
}

start_proxy() {
  local state_dir="$1"
  local config_template="$2"

  mkdir -p "$state_dir/cache"
  local proxy_ready=0
  local addr port template_content config_content squid_pid bridge_pid
  local readiness_host response
  for _ in {1..10}; do
    proxy_ready=0
    addr="127.$((RANDOM % 254 + 1)).$((RANDOM % 254 + 1)).$((RANDOM % 254 + 2))"
    port="$((20000 + RANDOM % 40000))"

    rm -f \
      "$state_dir/proxy.sock" \
      "$state_dir/squid.pid" \
      "$state_dir/squid.launch.pid" \
      "$state_dir/bridge.pid"

    template_content="$(cat "$config_template")"
    config_content="${template_content//@PROXY_DIR@/$state_dir}"
    config_content="${config_content//@PROXY_ADDR@/$addr}"
    config_content="${config_content//@PROXY_PORT@/$port}"
    printf '%s\n' "$config_content" >"$state_dir/squid.conf"

    setsid env -i \
      PATH="$PATH" \
      HOME="$state_dir" \
      TMPDIR="$state_dir" \
      squid -N -f "$state_dir/squid.conf" \
      >>"$state_dir/squid.log" 2>&1 &
    squid_pid=$!
    printf '%s\n' "$squid_pid" >"$state_dir/squid.launch.pid"

    setsid env -i \
      PATH="$PATH" \
      TMPDIR="$state_dir" \
      socat \
      UNIX-LISTEN:"$state_dir/proxy.sock",fork,mode=0600 \
      TCP:"$addr:$port" \
      </dev/null >>"$state_dir/bridge.log" 2>&1 &
    bridge_pid=$!
    printf '%s\n' "$bridge_pid" >"$state_dir/bridge.pid"

    # Readiness checks must exercise the whole path (Unix socket -> bridge ->
    # proxy), not just a listening socket: a bind mount or bridge that is
    # broken would otherwise pass startup and fail later with a generic
    # connection error. A request to a reserved name is expected to be denied,
    # but any HTTP response proves the proxy handled it end to end.
    readiness_host=harness-jail-readiness.invalid
    for _ in {1..100}; do
      if [ -S "$state_dir/proxy.sock" ]; then
        response=$(
          printf \
            'GET http://%s/ HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n' \
            "$readiness_host" "$readiness_host" \
            | timeout 1 \
              socat - UNIX-CONNECT:"$state_dir/proxy.sock" \
              2>/dev/null || true
        )
        case "$response" in
          *"HTTP/1."*)
            proxy_ready=1
            break
            ;;
        esac
      fi
      if ! kill -0 "$squid_pid" 2>/dev/null; then
        break
      fi
      if ! kill -0 "$bridge_pid" 2>/dev/null; then
        break
      fi
      sleep 0.05
    done

    if [ "$proxy_ready" = "1" ]; then
      printf '%s\n' "$port"
      return 0
    fi

    # A random port on the private loopback address can still collide with an
    # existing listener. Stop the partial attempt and pick a new address/port
    # pair.
    stop_proxy_process "$bridge_pid"
    stop_proxy_process "$squid_pid"
    rm -f \
      "$state_dir/squid.launch.pid" \
      "$state_dir/bridge.pid" \
      "$state_dir/squid.pid" \
      "$state_dir/proxy.sock"
  done
  return 1
}

stop_squid_graceful() {
  local state_dir="$1"
  local pid
  pid="$(squid_launch_pid "$state_dir")"
  local has_pid_file=0
  if [ -f "$state_dir/squid.launch.pid" ] || [ -f "$state_dir/squid.pid" ]; then
    has_pid_file=1
  fi
  [ "$has_pid_file" = "1" ] || return 0
  if [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then
    return 1
  fi

  local conf="$state_dir/squid.conf"
  if [ -f "$conf" ]; then
    env -i PATH="$PATH" HOME="$state_dir" TMPDIR="$state_dir" \
      squid -f "$conf" -k shutdown >/dev/null 2>&1 \
      || kill -TERM "$pid" 2>/dev/null || true
  else
    kill -TERM "$pid" 2>/dev/null || true
  fi

  for _ in {1..100}; do
    if ! kill -0 "$pid" 2>/dev/null; then
      return 0
    fi
    sleep 0.05
  done
  kill -TERM -- "-$pid" 2>/dev/null \
    || kill -TERM "$pid" 2>/dev/null || true
  sleep 0.2
  kill -KILL -- "-$pid" 2>/dev/null \
    || kill -KILL "$pid" 2>/dev/null || true
  return 1
}

stop_proxy() {
  local state_dir="$1"
  local graceful="$2"
  local cleanup_failed=0
  local bridge_pid squid_pid

  bridge_pid="$(read_pid "$state_dir/bridge.pid")"
  stop_proxy_process "$bridge_pid"

  squid_pid="$(squid_launch_pid "$state_dir")"
  if [ "$graceful" = "1" ]; then
    if ! stop_squid_graceful "$state_dir"; then
      cleanup_failed=1
    fi
  else
    stop_proxy_process "$squid_pid"
  fi
  return "$cleanup_failed"
}

pid_command() {
  local state_dir="$1"
  local pid
  pid="$(squid_launch_pid "$state_dir")"
  if [ -z "$pid" ]; then
    exit 1
  fi
  printf '%s\n' "$pid"
}

status_command() {
  local state_dir="$1"
  local pid
  pid="$(squid_launch_pid "$state_dir")"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    exit 0
  fi
  exit 1
}

parse_common() {
  state_dir=""
  config_template=""
  log_file=""
  max_files="0"
  graceful="0"
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --state-dir)
        state_dir="$2"
        shift 2
        ;;
      --config-template)
        config_template="$2"
        shift 2
        ;;
      --log-file)
        log_file="$2"
        shift 2
        ;;
      --max-files)
        max_files="$2"
        shift 2
        ;;
      --graceful)
        graceful="1"
        shift
        ;;
      *)
        die "unknown argument: $1"
        ;;
    esac
  done
}

main() {
  local command="${1:-}"
  if [ -z "$command" ]; then
    die "missing command"
  fi
  shift || true
  parse_common "$@"
  case "$command" in
    preflight)
      preflight "$log_file" "$max_files"
      ;;
    start)
      [ -n "$state_dir" ] || die "missing --state-dir"
      [ -n "$config_template" ] || die "missing --config-template"
      start_proxy "$state_dir" "$config_template"
      ;;
    rotate)
      [ -n "$state_dir" ] || die "missing --state-dir"
      [ -n "$log_file" ] || die "missing --log-file"
      rotate_audit_log "$state_dir" "$log_file" "$max_files"
      ;;
    stop)
      [ -n "$state_dir" ] || die "missing --state-dir"
      stop_proxy "$state_dir" "$graceful"
      ;;
    pid)
      [ -n "$state_dir" ] || die "missing --state-dir"
      pid_command "$state_dir"
      ;;
    status)
      [ -n "$state_dir" ] || die "missing --state-dir"
      status_command "$state_dir"
      ;;
    *)
      die "unknown command: $command"
      ;;
  esac
}

main "$@"
