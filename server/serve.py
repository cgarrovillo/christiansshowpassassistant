#!/usr/bin/env python3
"""
Static file server for PR review HTML artifacts.

Serves files from ../artifacts/ on localhost, starting at port 8192.
If the port is busy, auto-increments up to 8202.
Writes the active port to ../artifacts/.port so consumers can discover it.
"""

import http.server
import os
import signal
import socket
import sys
from pathlib import Path

ARTIFACTS_DIR = Path(__file__).resolve().parent.parent / "artifacts"
PORT_FILE = ARTIFACTS_DIR / ".port"
PID_FILE = ARTIFACTS_DIR / ".pid"
START_PORT = 8192
MAX_PORT = 8202


def _port_available(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        try:
            s.bind(("127.0.0.1", port))
            return True
        except OSError:
            return False


def _find_port() -> int:
    for port in range(START_PORT, MAX_PORT + 1):
        if _port_available(port):
            return port
    raise RuntimeError(f"No available port in range {START_PORT}-{MAX_PORT}")


def _cleanup(_signum=None, _frame=None):
    PORT_FILE.unlink(missing_ok=True)
    PID_FILE.unlink(missing_ok=True)
    sys.exit(0)


def main():
    ARTIFACTS_DIR.mkdir(parents=True, exist_ok=True)

    port = _find_port()

    PORT_FILE.write_text(str(port))
    PID_FILE.write_text(str(os.getpid()))

    signal.signal(signal.SIGTERM, _cleanup)
    signal.signal(signal.SIGINT, _cleanup)

    handler = http.server.SimpleHTTPRequestHandler
    server = http.server.HTTPServer(("127.0.0.1", port), handler)

    print(f"Serving {ARTIFACTS_DIR} on http://localhost:{port}")
    sys.stdout.flush()

    os.chdir(ARTIFACTS_DIR)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        _cleanup()


if __name__ == "__main__":
    main()
