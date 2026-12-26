# shellcheck disable=SC2329
set -eo pipefail

COREUTILS=@COREUTILS@
SOCAT=@SOCAT@

proxy_port="$1"
shift
case "$proxy_port" in
  ""|*[!0-9]*)
    echo "harness-jail: invalid proxy relay port" >&2
    exit 2
    ;;
esac

"$SOCAT" \
  TCP-LISTEN:"$proxy_port",fork,bind=127.0.0.1,reuseaddr \
  UNIX-CONNECT:/run/harness-jail/proxy.sock \
  </dev/null >/dev/null 2>&1 &
relay_pid=$!

stop_relay() {
  "$COREUTILS/kill" -TERM "$relay_pid" 2>/dev/null || true
  "$COREUTILS/sleep" 0.2
  "$COREUTILS/kill" -KILL "$relay_pid" 2>/dev/null || true
  wait "$relay_pid" 2>/dev/null || true
}

relay_cleanup() {
  status=$?
  trap - EXIT
  stop_relay
  exit "$status"
}
trap relay_cleanup EXIT

# As on the host side, verify the whole relay chain rather than just a
# listening TCP socket. Any HTTP response from the host proxy (normally
# 403 for this reserved name) proves the relay reached the proxy.
readiness_host=harness-jail-readiness.invalid
ready=0
for _ in {1..100}; do
  response=$(
    "$COREUTILS/printf" \
      'GET http://%s/ HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n' \
      "$readiness_host" "$readiness_host" \
      | "$COREUTILS/timeout" 1 \
        "$SOCAT" - TCP:127.0.0.1:"$proxy_port" \
        2>/dev/null || true
  )
  case "$response" in
    *"HTTP/1."*)
      ready=1
      break
      ;;
  esac
  if ! kill -0 "$relay_pid" 2>/dev/null; then
    echo "harness-jail: proxy relay exited before becoming ready" >&2
    exit 1
  fi
  "$COREUTILS/sleep" 0.05
done

if [ "$ready" != 1 ]; then
  echo "harness-jail: proxy relay did not become ready" >&2
  exit 1
fi

# Non-interactive shells give asynchronous commands /dev/null on stdin and
# ignore SIGINT/SIGQUIT. Preserve the caller's stdin and restore default
# signal handling so interactive TUI commands work through the relay.
exec 3<&0
( trap - INT QUIT; exec "$@" ) <&3 &
harness_pid=$!
exec 3<&-

# Forward termination to the harness, then keep waiting until it has
# actually exited so its exit status is preserved.
trap 'kill -TERM "$harness_pid" 2>/dev/null || true' TERM
trap 'kill -INT "$harness_pid" 2>/dev/null || true' INT

status=0
set +e
while :; do
  wait "$harness_pid"
  status=$?
  kill -0 "$harness_pid" 2>/dev/null || break
done
set -e

exit "$status"
