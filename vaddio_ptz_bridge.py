#!/usr/bin/env python3
"""
Vaddio ConferenceSHOT AV HTTP-to-Telnet PTZ Bridge for Agent DVR.

Exposes a lightweight local HTTP API (default: http://127.0.0.1:8765/ptz)
that translates Agent DVR PTZ.json HTTP commands into Vaddio Telnet CLI
commands over a persistent, auto-reconnecting Telnet session.

Usage:
    python vaddio_ptz_bridge.py

Endpoints:
    GET /ptz?action=left[&speed=10]
    GET /ptz?action=right[&speed=10]
    GET /ptz?action=up[&speed=8]
    GET /ptz?action=down[&speed=8]
    GET /ptz?action=left_up
    GET /ptz?action=right_up
    GET /ptz?action=left_down
    GET /ptz?action=right_down
    GET /ptz?action=stop
    GET /ptz?action=zoom_in[&speed=3]
    GET /ptz?action=zoom_out[&speed=3]
    GET /ptz?action=zoom_stop
    GET /ptz?action=home
    GET /ptz?action=preset_recall&preset=1
    GET /ptz?action=preset_store&preset=1
    GET /ptz?action=standby_on
    GET /ptz?action=standby_off
    GET /ptz?action=recalibrate
    GET /status
    GET /health
"""

import json
import logging
from logging.handlers import RotatingFileHandler
import os
import re
import socket
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

# =============================================================================
# Configuration (edit directly here or override via environment variables)
# =============================================================================
VADDIO_HOST = os.environ.get("VADDIO_HOST", "vaddio-conferenceshot-av-d8-80-39-a9-68-08.lan")
VADDIO_PORT = int(os.environ.get("VADDIO_PORT", "23"))
VADDIO_USER = os.environ.get("VADDIO_USER", "admin")
VADDIO_PASS = os.environ.get("VADDIO_PASS", "password")

LISTEN_HOST = os.environ.get("BRIDGE_HOST", "127.0.0.1")
LISTEN_PORT = int(os.environ.get("BRIDGE_PORT", "8765"))

# Default movement speeds (Vaddio ranges: pan 1-24, tilt 1-20, zoom 1-7)
DEFAULT_PAN_SPEED = int(os.environ.get("VADDIO_PAN_SPEED", "10"))
DEFAULT_TILT_SPEED = int(os.environ.get("VADDIO_TILT_SPEED", "8"))
DEFAULT_ZOOM_SPEED = int(os.environ.get("VADDIO_ZOOM_SPEED", "3"))

SOCKET_TIMEOUT = float(os.environ.get("VADDIO_TIMEOUT", "4.0"))
LOG_LEVEL = os.environ.get("LOG_LEVEL", "INFO").upper()

# =============================================================================
# Logging
# =============================================================================
LOG_FILE = os.environ.get(
    "BRIDGE_LOG_FILE",
    os.path.join(os.path.dirname(os.path.abspath(__file__)), "bridge.log"),
)
_handlers = [logging.StreamHandler()]
try:
    _handlers.append(RotatingFileHandler(LOG_FILE, maxBytes=1_000_000, backupCount=2, encoding="utf-8"))
except OSError:
    pass

logging.basicConfig(
    level=getattr(logging, LOG_LEVEL, logging.INFO),
    format="%(asctime)s [%(levelname)s] %(message)s",
    handlers=_handlers,
)
log = logging.getLogger("vaddio-ptz-bridge")

ANSI_RE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


def strip_telnet_and_ansi(data: bytes) -> str:
    """Strip Telnet IAC negotiation bytes and ANSI escape codes."""
    out = bytearray()
    i = 0
    n = len(data)
    while i < n:
        b = data[i]
        if b == 0xFF and i + 1 < n:  # IAC
            cmd = data[i + 1]
            if cmd in (0xFB, 0xFC, 0xFD, 0xFE) and i + 2 < n:
                i += 3
                continue
            elif cmd == 0xFA:  # Subnegotiation until IAC SE (0xFF 0xF0)
                i += 2
                while i + 1 < n and not (data[i] == 0xFF and data[i + 1] == 0xF0):
                    i += 1
                i += 2
                continue
            else:
                i += 2
                continue
        out.append(b)
        i += 1
    text = out.decode("utf-8", errors="ignore")
    return ANSI_RE.sub("", text)


class VaddioTelnetClient:
    """Thread-safe persistent Telnet client for Vaddio ConferenceSHOT AV."""

    def __init__(self, host: str, port: int, username: str, password: str, timeout: float = 4.0):
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.timeout = timeout
        self._sock = None
        self._lock = threading.Lock()
        self._last_activity = 0.0

    def _close_unlocked(self):
        if self._sock is not None:
            try:
                self._sock.close()
            except Exception:
                pass
            self._sock = None

    def _read_until(self, sock: socket.socket, markers, timeout: float = 3.0) -> str:
        deadline = time.monotonic() + timeout
        buf = b""
        sock.settimeout(0.25)
        while time.monotonic() < deadline:
            try:
                chunk = sock.recv(4096)
                if not chunk:
                    raise ConnectionError("Vaddio closed Telnet connection")
                buf += chunk
                text = strip_telnet_and_ansi(buf)
                for m in markers:
                    if m in text:
                        return text
            except socket.timeout:
                continue
        return strip_telnet_and_ansi(buf)

    def _connect_unlocked(self):
        self._close_unlocked()
        log.info("Connecting to Vaddio Telnet at %s:%d ...", self.host, self.port)
        sock = socket.create_connection((self.host, self.port), timeout=self.timeout)
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)

        banner = self._read_until(sock, ["login:", "> "], timeout=self.timeout)
        if "login:" in banner.lower():
            sock.sendall((self.username + "\r\n").encode("ascii"))
            pw_prompt = self._read_until(sock, ["Password:", "> "], timeout=self.timeout)
            if "password:" in pw_prompt.lower():
                sock.sendall((self.password + "\r\n").encode("ascii"))
                welcome = self._read_until(sock, ["> ", "Login incorrect", "login:"], timeout=self.timeout)
                if "> " not in welcome:
                    sock.close()
                    raise PermissionError(f"Vaddio Telnet login failed: {welcome.strip()}")
        elif "> " not in banner:
            sock.close()
            raise ConnectionError(f"Unexpected Vaddio Telnet banner: {banner.strip()}")

        self._sock = sock
        self._last_activity = time.monotonic()
        log.info("Authenticated to Vaddio Telnet CLI.")

    def _ensure_connected_unlocked(self):
        # Proactively reconnect if idle > 4 minutes (Vaddio idle timeout)
        if self._sock is None or (time.monotonic() - self._last_activity) > 240:
            self._connect_unlocked()

    def send_commands(self, commands):
        """Send one or more CLI commands and return list of (cmd, response, ok)."""
        if isinstance(commands, str):
            commands = [commands]

        with self._lock:
            last_err = None
            for attempt in range(2):
                try:
                    self._ensure_connected_unlocked()
                    results = []
                    for cmd in commands:
                        self._sock.sendall((cmd + "\r\n").encode("ascii"))
                        resp = self._read_until(self._sock, ["\n> ", "\r> "], timeout=self.timeout)
                        self._last_activity = time.monotonic()
                        cleaned = resp.strip()
                        ok = "ERROR" not in cleaned and "Syntax error" not in cleaned
                        results.append({"command": cmd, "response": cleaned, "ok": ok})
                    return results
                except Exception as exc:
                    last_err = exc
                    log.warning("Telnet attempt %d failed (%s); reconnecting...", attempt + 1, exc)
                    self._close_unlocked()
            raise last_err


def clamp(val: int, lo: int, hi: int) -> int:
    return max(lo, min(hi, val))


def build_vaddio_commands(action: str, params: dict):
    """Map an HTTP PTZ action to Vaddio ConferenceSHOT AV Telnet commands."""
    action = action.strip().lower()

    def get_int(name: str, default: int, lo: int, hi: int) -> int:
        try:
            return clamp(int(params.get(name, [default])[0]), lo, hi)
        except (ValueError, TypeError, IndexError):
            return default

    pan_speed = get_int("speed", DEFAULT_PAN_SPEED, 1, 24)
    tilt_speed = get_int("speed", DEFAULT_TILT_SPEED, 1, 20)
    zoom_speed = get_int("speed", DEFAULT_ZOOM_SPEED, 1, 7)

    if action == "left":
        return [f"camera pan left {pan_speed}"]
    if action == "right":
        return [f"camera pan right {pan_speed}"]
    if action == "up":
        return [f"camera tilt up {tilt_speed}"]
    if action == "down":
        return [f"camera tilt down {tilt_speed}"]
    if action == "left_up":
        return [f"camera pan left {pan_speed}", f"camera tilt up {tilt_speed}"]
    if action == "right_up":
        return [f"camera pan right {pan_speed}", f"camera tilt up {tilt_speed}"]
    if action == "left_down":
        return [f"camera pan left {pan_speed}", f"camera tilt down {tilt_speed}"]
    if action == "right_down":
        return [f"camera pan right {pan_speed}", f"camera tilt down {tilt_speed}"]
    if action == "stop":
        return ["camera pan stop", "camera tilt stop", "camera zoom stop"]
    if action == "pan_stop":
        return ["camera pan stop"]
    if action == "tilt_stop":
        return ["camera tilt stop"]
    if action == "zoom_in":
        return [f"camera zoom in {zoom_speed}"]
    if action == "zoom_out":
        return [f"camera zoom out {zoom_speed}"]
    if action == "zoom_stop":
        return ["camera zoom stop"]
    if action in ("home", "center"):
        return ["camera home"]
    if action == "preset_recall":
        preset = get_int("preset", 1, 1, 16)
        return [f"camera preset recall {preset}"]
    if action == "preset_store":
        preset = get_int("preset", 1, 1, 16)
        return [f"camera preset store {preset}"]
    if action == "standby_on":
        return ["camera standby on"]
    if action == "standby_off":
        return ["camera standby off"]
    if action == "recalibrate":
        return ["camera recalibrate"]
    if action == "status":
        return ["camera standby get", "camera ptz-position get"]

    return None


client = VaddioTelnetClient(
    host=VADDIO_HOST,
    port=VADDIO_PORT,
    username=VADDIO_USER,
    password=VADDIO_PASS,
    timeout=SOCKET_TIMEOUT,
)


class PTZRequestHandler(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        log.info("%s - %s", self.address_string(), format % args)

    def _send_json(self, code: int, payload: dict):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        parsed = urlparse(self.path)
        path = parsed.path.rstrip("/") or "/"
        params = parse_qs(parsed.query)

        if path == "/health":
            self._send_json(200, {"status": "ok", "target": f"{VADDIO_HOST}:{VADDIO_PORT}"})
            return

        if path == "/status":
            try:
                res = client.send_commands(["camera standby get", "camera ptz-position get"])
                self._send_json(200, {"status": "ok", "results": res})
            except Exception as exc:
                log.error("Status error: %s", exc)
                self._send_json(502, {"status": "error", "error": str(exc)})
            return

        if path == "/ptz":
            action = params.get("action", [""])[0]
            cmds = build_vaddio_commands(action, params)
            if not cmds:
                self._send_json(400, {"status": "error", "error": f"Unknown action: {action!r}"})
                return
            try:
                res = client.send_commands(cmds)
                self._send_json(200, {"status": "ok", "action": action, "results": res})
            except Exception as exc:
                log.error("PTZ action %r failed: %s", action, exc)
                self._send_json(502, {"status": "error", "action": action, "error": str(exc)})
            return

        self._send_json(404, {"status": "error", "error": "Not found. Use /ptz?action=..., /status, or /health"})


def main():
    server = ThreadingHTTPServer((LISTEN_HOST, LISTEN_PORT), PTZRequestHandler)
    log.info(
        "Vaddio PTZ Bridge listening on http://%s:%d -> telnet://%s:%d (user=%s)",
        LISTEN_HOST,
        LISTEN_PORT,
        VADDIO_HOST,
        VADDIO_PORT,
        VADDIO_USER,
    )
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        log.info("Shutting down Vaddio PTZ Bridge.")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
