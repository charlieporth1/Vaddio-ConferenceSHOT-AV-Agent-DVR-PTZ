#!/usr/bin/env bash
#
# Installs and configures the Vaddio ConferenceSHOT AV HTTP-to-Telnet PTZ bridge
# for Agent DVR on macOS (launchd).
#
# Usage:
#   ./install_macos.sh [options]           # User LaunchAgent (starts at login)
#   sudo ./install_macos.sh [options]      # System LaunchDaemon (starts at boot)
#
# Options:
#   --agent-dir DIR      Agent DVR directory (default: auto-detect /Applications/Agent or ~/Applications/Agent)
#   --install-dir DIR    Bridge install directory (default: /usr/local/share/vaddio-ptz-bridge if root, else ~/Library/Application Support/VaddioPTZ)
#   --camera-id ID       Agent DVR camera ID to configure (default: 1)
#   --skip-camera        Do not modify objects.json (only install bridge and patch PTZ.json)
#   --host HOST          Vaddio camera hostname or IP
#   --port PORT          Vaddio Telnet port (default: 23)
#   --user USER          Vaddio username (default: admin)
#   --pass PASS          Vaddio password (default: password)
#   --bridge-host HOST   Local HTTP bind address (default: 127.0.0.1)
#   --bridge-port PORT   Local HTTP listen port (default: 8765)
#   --uninstall          Unload and remove the launchd service and install directory
#   -h, --help           Show this help message

set -euo pipefail

AGENT_DIR="${AGENT_DIR:-}"
INSTALL_DIR="${INSTALL_DIR:-}"
CAMERA_ID="${CAMERA_ID:-1}"
SKIP_CAMERA=0
VADDIO_HOST="${VADDIO_HOST:-vaddio-conferenceshot-av-d8-80-39-a9-68-08.lan}"
VADDIO_PORT="${VADDIO_PORT:-23}"
VADDIO_USER="${VADDIO_USER:-admin}"
VADDIO_PASS="${VADDIO_PASS:-password}"
BRIDGE_HOST="${BRIDGE_HOST:-127.0.0.1}"
BRIDGE_PORT="${BRIDGE_PORT:-8765}"
UNINSTALL=0
LABEL="com.vaddio.ptzbridge"

usage() {
    sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --agent-dir)   AGENT_DIR="$2"; shift 2 ;;
        --install-dir) INSTALL_DIR="$2"; shift 2 ;;
        --camera-id)   CAMERA_ID="$2"; shift 2 ;;
        --skip-camera) SKIP_CAMERA=1; shift ;;
        --host)        VADDIO_HOST="$2"; shift 2 ;;
        --port)        VADDIO_PORT="$2"; shift 2 ;;
        --user)        VADDIO_USER="$2"; shift 2 ;;
        --pass)        VADDIO_PASS="$2"; shift 2 ;;
        --bridge-host) BRIDGE_HOST="$2"; shift 2 ;;
        --bridge-port) BRIDGE_PORT="$2"; shift 2 ;;
        --uninstall)   UNINSTALL=1; shift ;;
        -h|--help)     usage; exit 0 ;;
        *)             echo "[ERROR] Unknown option: $1" >&2; usage; exit 1 ;;
    esac
done

if [[ $EUID -eq 0 ]]; then
    PLIST_DIR="/Library/LaunchDaemons"
    DOMAIN="system"
    INSTALL_DIR="${INSTALL_DIR:-/usr/local/share/vaddio-ptz-bridge}"
else
    PLIST_DIR="${HOME}/Library/LaunchAgents"
    DOMAIN="gui/$(id -u)"
    INSTALL_DIR="${INSTALL_DIR:-${HOME}/Library/Application Support/VaddioPTZ}"
fi
PLIST_FILE="${PLIST_DIR}/${LABEL}.plist"

if [[ "$UNINSTALL" -eq 1 ]]; then
    echo "[INFO] Uninstalling ${LABEL} (${DOMAIN})..."
    launchctl bootout "${DOMAIN}/${LABEL}" 2>/dev/null || launchctl unload "${PLIST_FILE}" 2>/dev/null || true
    rm -f "${PLIST_FILE}"
    rm -rf "${INSTALL_DIR}"
    echo "[DONE] Removed ${LABEL} and ${INSTALL_DIR}."
    exit 0
fi

# Resolve Python 3
PYTHON_BIN="$(command -v python3 || true)"
if [[ -z "$PYTHON_BIN" ]]; then
    echo "[ERROR] python3 not found. Please install Python 3 (e.g. brew install python)." >&2
    exit 1
fi
echo "[INFO] Using Python: ${PYTHON_BIN}"

# Auto-detect Agent DVR directory if not provided
if [[ -z "$AGENT_DIR" ]]; then
    for candidate in "/Applications/Agent" "${HOME}/Applications/Agent" "/Users/Shared/Agent" "/opt/AgentDVR"; do
        if [[ -f "${candidate}/PTZ.json" ]]; then
            AGENT_DIR="$candidate"
            break
        fi
    done
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for req in vaddio_ptz_bridge.py ptz_entry_vaddio.json; do
    if [[ ! -f "${SCRIPT_DIR}/${req}" ]]; then
        echo "[ERROR] Missing required file: ${SCRIPT_DIR}/${req}" >&2
        exit 1
    fi
done

# 1. Copy files to install directory
echo "[INFO] Installing files to ${INSTALL_DIR}..."
mkdir -p "${INSTALL_DIR}" "${PLIST_DIR}"
for f in vaddio_ptz_bridge.py ptz_entry_vaddio.json install_macos.sh README.md; do
    if [[ -f "${SCRIPT_DIR}/${f}" ]]; then
        cp -f "${SCRIPT_DIR}/${f}" "${INSTALL_DIR}/${f}"
    fi
done
chmod +x "${INSTALL_DIR}/vaddio_ptz_bridge.py"
[[ -f "${INSTALL_DIR}/install_macos.sh" ]] && chmod +x "${INSTALL_DIR}/install_macos.sh"

# 2. Create & load launchd plist
echo "[INFO] Configuring launchd service '${LABEL}' at ${PLIST_FILE}..."
launchctl bootout "${DOMAIN}/${LABEL}" 2>/dev/null || launchctl unload "${PLIST_FILE}" 2>/dev/null || true

cat > "${PLIST_FILE}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${PYTHON_BIN}</string>
        <string>-u</string>
        <string>${INSTALL_DIR}/vaddio_ptz_bridge.py</string>
    </array>
    <key>WorkingDirectory</key>
    <string>${INSTALL_DIR}</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>VADDIO_HOST</key>
        <string>${VADDIO_HOST}</string>
        <key>VADDIO_PORT</key>
        <string>${VADDIO_PORT}</string>
        <key>VADDIO_USER</key>
        <string>${VADDIO_USER}</string>
        <key>VADDIO_PASS</key>
        <string>${VADDIO_PASS}</string>
        <key>BRIDGE_HOST</key>
        <string>${BRIDGE_HOST}</string>
        <key>BRIDGE_PORT</key>
        <string>${BRIDGE_PORT}</string>
        <key>BRIDGE_LOG_FILE</key>
        <string>${INSTALL_DIR}/bridge.log</string>
    </dict>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${INSTALL_DIR}/stdout.log</string>
    <key>StandardErrorPath</key>
    <string>${INSTALL_DIR}/stderr.log</string>
</dict>
</plist>
EOF

chmod 600 "${PLIST_FILE}"
launchctl bootstrap "${DOMAIN}" "${PLIST_FILE}" 2>/dev/null || launchctl load -w "${PLIST_FILE}"

# Health check
BRIDGE_URL="http://${BRIDGE_HOST}:${BRIDGE_PORT}"
HEALTHY=0
for _ in $(seq 1 15); do
    sleep 1
    if HEALTH_OUT="$(curl -fsS --max-time 2 "${BRIDGE_URL}/health" 2>/dev/null)"; then
        echo "[OK] Bridge health check passed: ${HEALTH_OUT}"
        HEALTHY=1
        break
    fi
done
if [[ "$HEALTHY" -ne 1 ]]; then
    echo "[WARN] Bridge health check did not respond within 15s. Check ${INSTALL_DIR}/stderr.log" >&2
fi

# 3. Patch Agent DVR PTZ.json and objects.json (if Agent DVR is present locally)
if [[ -n "$AGENT_DIR" && -f "${AGENT_DIR}/PTZ.json" ]]; then
    echo "[INFO] Found Agent DVR at ${AGENT_DIR}"

    AGENT_PLIST=""
    for p in "/Library/LaunchDaemons/com.ispy.agent.dvr.plist" "${HOME}/Library/LaunchAgents/com.ispy.agent.dvr.plist"; do
        if [[ -f "$p" ]]; then
            AGENT_PLIST="$p"
            break
        fi
    done

    if [[ -n "$AGENT_PLIST" ]]; then
        echo "[INFO] Stopping Agent DVR launchd service (${AGENT_PLIST})..."
        launchctl unload "${AGENT_PLIST}" 2>/dev/null || true
    fi
    if pgrep -x Agent >/dev/null 2>&1; then
        echo "[INFO] Stopping Agent process(es)..."
        pkill -x Agent || true
        sleep 2
    fi

    STAMP="$(date +%Y%m%d_%H%M%S)"
    PTZ_JSON="${AGENT_DIR}/PTZ.json"
    cp -f "${PTZ_JSON}" "${PTZ_JSON}.bak_${STAMP}"

    "${PYTHON_BIN}" - "${PTZ_JSON}" "${INSTALL_DIR}/ptz_entry_vaddio.json" <<'PYEOF'
import json, sys
ptz_path, entry_path = sys.argv[1], sys.argv[2]
with open(ptz_path, "r", encoding="utf-8-sig") as f:
    data = json.load(f)
with open(entry_path, "r", encoding="utf-8") as f:
    entry = json.load(f)
cams = data.get("Camera", [])
replaced = False
for i, c in enumerate(cams):
    makes = c.get("Makes") or []
    is_vaddio = any(m.get("Name") == "Vaddio" and m.get("Model") == "ConferenceSHOT AV" for m in makes)
    if str(c.get("id")) == str(entry["id"]) or is_vaddio:
        cams[i] = entry
        replaced = True
        break
if not replaced:
    cams.append(entry)
data["Camera"] = cams
with open(ptz_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
print(f"[OK] PTZ.json updated (replaced={replaced}, id={entry['id']})")
PYEOF

    OBJECTS_JSON="${AGENT_DIR}/Media/XML/objects.json"
    if [[ "$SKIP_CAMERA" -eq 0 && -f "${OBJECTS_JSON}" ]]; then
        cp -f "${OBJECTS_JSON}" "${OBJECTS_JSON}.bak_${STAMP}"
        "${PYTHON_BIN}" - "${OBJECTS_JSON}" "${CAMERA_ID}" "275" "${BRIDGE_URL}" "${BRIDGE_PORT}" <<'PYEOF'
import json, sys
obj_path, cam_id, ptz_id, url_base, port = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4], int(sys.argv[5])
with open(obj_path, "r", encoding="utf-8-sig") as f:
    data = json.load(f)
found = False
for cam in data.get("cameras", []):
    if int(cam.get("id", -1)) == cam_id:
        cam["ptzprovider"] = 0
        cam["ptz"] = ptz_id
        settings = cam.setdefault("settings", {})
        settings["ptzurlbase"] = url_base
        settings["ptzport"] = port
        found = True
        print(f"[OK] Configured Camera {cam_id} ({cam.get('name')}): ptzprovider=0, ptz={ptz_id}, ptzurlbase={url_base}, ptzport={port}")
        break
if not found:
    print(f"[WARN] Camera ID {cam_id} not found in {obj_path}; skipped camera binding.")
else:
    with open(obj_path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
PYEOF
    fi

    if [[ -n "$AGENT_PLIST" ]]; then
        echo "[INFO] Starting Agent DVR launchd service..."
        launchctl load -w "${AGENT_PLIST}" 2>/dev/null || true
    else
        echo "[INFO] Please restart Agent DVR to reload PTZ.json."
    fi
else
    echo "[INFO] Agent DVR directory not found locally (use --agent-dir DIR if installed elsewhere)."
    echo "[INFO] The PTZ bridge is running at ${BRIDGE_URL}."
fi

echo "[DONE] Vaddio ConferenceSHOT AV PTZ bridge installed successfully."
