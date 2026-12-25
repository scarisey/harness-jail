import argparse
import ctypes
import datetime
import json
import os
import re
import stat
import sys

READINESS_HOST = "harness-jail-readiness.invalid"
REQUEST_RE = re.compile(r"^Request \(file descriptor \d+\): (.+)$")

FNM_NOMATCH = 1


def timestamp():
    now = datetime.datetime.now(datetime.timezone.utc)
    return now.isoformat(timespec="milliseconds").replace("+00:00", "Z")


def load_fnmatch():
    libc = ctypes.CDLL(None)
    fnmatch = libc.fnmatch
    fnmatch.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int]
    fnmatch.restype = ctypes.c_int
    return fnmatch


FNM_FNMATCH = load_fnmatch()


def host_matches(patterns, host):
    encoded_host = host.encode("utf-8", "surrogateescape")
    for pattern in patterns:
        encoded_pattern = pattern.encode("utf-8", "surrogateescape")
        if FNM_FNMATCH(encoded_pattern, encoded_host, 0) == 0:
            return True
    return False


def parse_authority(authority, default_port):
    host = authority.split("/", 1)[0]
    if "@" in host:
        host = host.split("@", 1)[1]

    port = default_port
    colon = host.rfind(":")
    if colon != -1 and "]" not in host[colon:]:
        match = re.match(r"^[0-9]+", host[colon + 1 :])
        if match is None:
            return None
        port = int(match.group(0))
        host = host[:colon]

    if host.startswith("[") and host.endswith("]"):
        host = host[1:-1]

    if not host or not (0 < port <= 65535):
        return None
    return host, port


def parse_request(line):
    if "]: " in line:
        line = line.split("]: ", 1)[1]
    match = REQUEST_RE.match(line)
    if match is None:
        return None

    fields = match.group(1).split()
    if len(fields) < 2:
        return None

    method, target = fields[0], fields[1]
    if method == "CONNECT":
        parsed = parse_authority(target, 443)
        if parsed is None:
            return None
        host, port = parsed
        return method, "https", host, port

    if target[:7].lower() == "http://":
        parsed = parse_authority(target[7:], 80)
        if parsed is None:
            return None
        host, port = parsed
        return method, "http", host, port

    return None


def classify(patterns, connect_ports, method, scheme, host, port):
    if host == READINESS_HOST:
        return None

    if method == "CONNECT" and port not in connect_ports:
        return "denied", "connect_port_not_allowed"

    if not host_matches(patterns, host):
        return "denied", "host_not_allowlisted"

    return "allowed", None


class LogWriter:
    def __init__(self, config):
        self.path = config["logFile"]
        self.max_bytes = int(config["maxBytes"])
        self.max_files = int(config["maxFiles"])
        self.fd = None
        self.size = 0

    def _validate_path(self):
        if not isinstance(self.path, str) or not os.path.isabs(self.path) or self.path == "/":
            raise RuntimeError("audit log path must be an absolute file path")
        if self.max_bytes <= 0:
            raise RuntimeError("audit log maxBytes must be positive")
        if self.max_files < 0:
            raise RuntimeError("audit log maxFiles must be non-negative")

        parent = os.path.dirname(self.path) or "/"
        if not os.path.isdir(parent):
            raise RuntimeError(f"audit log directory does not exist: {parent}")
        if not os.access(parent, os.W_OK | os.X_OK):
            raise RuntimeError(f"audit log directory is not writable: {parent}")

        for path in [self.path] + [
            f"{self.path}.{index}" for index in range(1, self.max_files + 1)
        ]:
            try:
                st = os.lstat(path)
            except FileNotFoundError:
                continue
            if not stat.S_ISREG(st.st_mode):
                raise RuntimeError(f"audit log path is not a regular file: {path}")

    def _open(self):
        flags = os.O_WRONLY | os.O_APPEND | os.O_CREAT
        if hasattr(os, "O_NOFOLLOW"):
            flags |= os.O_NOFOLLOW
        try:
            fd = os.open(self.path, flags, 0o600)
        except OSError as exc:
            raise RuntimeError(f"cannot open audit log {self.path}: {exc}") from exc
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            os.close(fd)
            raise RuntimeError(f"audit log path is not a regular file: {self.path}")
        os.fchmod(fd, 0o600)
        self.fd = fd
        self.size = st.st_size

    def close(self):
        if self.fd is not None:
            os.close(self.fd)
            self.fd = None

    def rotate(self):
        self.close()
        if self.max_files == 0:
            if os.path.lexists(self.path):
                os.unlink(self.path)
        else:
            oldest = f"{self.path}.{self.max_files}"
            if os.path.lexists(oldest):
                os.unlink(oldest)
            for index in range(self.max_files - 1, 0, -1):
                source = f"{self.path}.{index}"
                destination = f"{self.path}.{index + 1}"
                if os.path.lexists(source):
                    os.replace(source, destination)
                elif os.path.lexists(destination):
                    os.unlink(destination)
            if os.path.lexists(self.path):
                os.replace(self.path, f"{self.path}.1")
        self._open()

    def open_for_preflight(self):
        self._validate_path()
        self._open()
        if self.size >= self.max_bytes:
            self.rotate()
        self.close()

    def open_for_append(self):
        self._validate_path()
        self._open()
        if self.size >= self.max_bytes:
            self.rotate()

    def write_line(self, line):
        data = line.encode("ascii")
        if self.size > 0 and self.size + len(data) > self.max_bytes:
            self.rotate()
        view = memoryview(data)
        while view:
            written = os.write(self.fd, view)
            view = view[written:]
        self.size += len(data)


def emit(config, writer, line):
    parsed = parse_request(line)
    if parsed is None:
        return

    method, scheme, host, port = parsed
    classification = classify(
        config["patterns"],
        set(config["connectPorts"]),
        method,
        scheme,
        host,
        port,
    )
    if classification is None:
        return

    decision, reason = classification
    record = {
        "timestamp": timestamp(),
        "decision": decision,
    }
    if reason is not None:
        record["reason"] = reason
    record.update(
        {
            "scheme": scheme,
            "host": host,
            "port": port,
        }
    )
    writer.write_line(json.dumps(record, separators=(",", ":")) + "\n")


def run_stream(config, writer):
    buffered = b""
    while True:
        chunk = os.read(0, 65536)
        if not chunk:
            break
        buffered += chunk
        while b"\n" in buffered:
            raw, buffered = buffered.split(b"\n", 1)
            emit(config, writer, raw.decode("utf-8", "replace"))
    if buffered:
        emit(config, writer, buffered.decode("utf-8", "replace"))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", required=True)
    parser.add_argument("--preflight", action="store_true")
    args = parser.parse_args()

    try:
        with open(args.config, "r", encoding="utf-8") as config_file:
            config = json.load(config_file)

        writer = LogWriter(config)
        if args.preflight:
            writer.open_for_preflight()
            return 0

        writer.open_for_append()
        try:
            run_stream(config, writer)
        finally:
            writer.close()
        return 0
    except Exception as exc:
        print(f"harness-jail: audit log error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
