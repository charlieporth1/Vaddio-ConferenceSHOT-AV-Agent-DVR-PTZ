#!/usr/bin/env bash
#
# Installs and configures the Vaddio ConferenceSHOT AV HTTP-to-Telnet PTZ bridge
# for Agent DVR on Linux (systemd).
#
# Usage:
#   sudo ./install_linux.sh [options]
#
# Options:
#   --agent-dir DIR      Agent DVR directory (default: auto-detect /opt/AgentDVR or /usr/local/AgentDVR)
#   --install-dir DIR    Bridge install directory (default: /opt/vaddio-ptz-bridge)
#   --camera-id ID       Agent DVR camera ID to configure (default: 1)
#   --skip-camera        Do not modify objects.json (only install bridge and patch PTZ.json)
#   --host HOST          Vaddio camera hostname or IP
#   --port PORT          Vaddio Telnet port (default: 23)
#   --user USER          Vaddio username (default: admin)
#   --pass PASS          Vaddio password (default: password)
#   --bridge-host HOST   Local HTTP bind address (default: 127.0.0.1)
#   --bridge-port PORT   Local HTTP listen port (default: 8765)
#   --uninstall          Stop and remove the systemd service and install directory
#   -h, --help           Show this help message

set -euo pipefail

AGENT_DIR="${AGENT_DIR:-}"
INSTALL_DIR="${INSTALL_DIR:-/opt/vaddio-ptz-bridge}"
CAMERA_ID="${CAMERA_ID:-1}"
SKIP_CAMERA=0
VADDIO_HOST="${VADDIO_HOST:-vaddio-conferenceshot-av-d8-80-39-a9-68-08.lan}"
VADDIO_PORT="${VADDIO_PORT:-23}"
VADDIO_USER="${VADDIO_USER:-admin}"
VADDIO_PASS="${VADDIO_PASS:-password}"
BRIDGE_HOST="${BRIDGE_HOST:-127.0.0.1}"
BRIDGE_PORT="${BRIDGE_PORT:-8765}"
UNINSTALL=0
SERVICE_NAME="vaddio-ptz-bridge"
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
ENV_FILE="/etc/default/${SERVICE_NAME}"

usage() {
    sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'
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

if [[ $EUID -ne 0 ]]; then
    echo "[ERROR] Please run as root (e.g. sudo $0 $*)" >&2
    exit 1
fi

if [[ "$UNINSTALL" -eq 1 ]]; then
    echo "[INFO] Uninstalling ${SERVICE_NAME}..."
    systemctl stop "${SERVICE_NAME}" 2>/dev/null || true
    systemctl disable "${SERVICE_NAME}" 2>/dev/null || true
    rm -f "${SERVICE_FILE}" "${ENV_FILE}"
    systemctl daemon-reload
    rm -rf "${INSTALL_DIR}"
    echo "[DONE] Removed ${SERVICE_NAME} and ${INSTALL_DIR}."
    exit 0
fi

# Resolve Python 3
PYTHON_BIN="$(command -v python3 || true)"
if [[ -z "$PYTHON_BIN" ]]; then
    echo "[ERROR] python3 not found. Please install Python 3." >&2
    exit 1
fi
echo "[INFO] Using Python: ${PYTHON_BIN}"

# Auto-detect Agent DVR directory if not provided
if [[ -z "$AGENT_DIR" ]]; then
    for candidate in /opt/AgentDVR /usr/local/AgentDVR /AgentDVR "$HOME/AgentDVR"; do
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
mkdir -p "${INSTALL_DIR}"
for f in vaddio_ptz_bridge.py ptz_entry_vaddio.json install_linux.sh README.md; do
    if [[ -f "${SCRIPT_DIR}/${f}" ]]; then
        cp -f "${SCRIPT_DIR}/${f}" "${INSTALL_DIR}/${f}"
    fi
done
chmod +x "${INSTALL_DIR}/vaddio_ptz_bridge.py"
[[ -f "${INSTALL_DIR}/install_linux.sh" ]] && chmod +x "${INSTALL_DIR}/install_linux.sh"

# 2. Write environment configuration file (readable only by root)
cat > "${ENV_FILE}" <<EOF
VADDIO_HOST=${VADDIO_HOST}
VADDIO_PORT=${VADDIO_PORT}
VADDIO_USER=${VADDIO_USER}
VADDIO_PASS=${VADDIO_PASS}
BRIDGE_HOST=${BRIDGE_HOST}
BRIDGE_PORT=${BRIDGE_PORT}
BRIDGE_LOG_FILE=${INSTALL_DIR}/bridge.log
EOF
chmod 600 "${ENV_FILE}"

# 3. Create & start systemd service
echo "[INFO] Configuring systemd service '${SERVICE_NAME}'..."
cat > "${SERVICE_FILE}" <<EOF
[Unit]
Description=Vaddio ConferenceSHOT AV HTTP-to-Telnet PTZ Bridge (Agent DVR)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${INSTALL_DIR}
EnvironmentFile=${ENV_FILE}
ExecStart=${PYTHON_BIN} -u ${INSTALL_DIR}/vaddio_ptz_bridge.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable "${SERVICE_NAME}"
systemctl restart "${SERVICE_NAME}"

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
    echo "[WARN] Bridge health check did not respond within 15s. Check: journalctl -u ${SERVICE_NAME} -n 30" >&2
fi

# 4. Patch Agent DVR PTZ.json and objects.json (if Agent DVR is present locally)
if [[ -n "$AGENT_DIR" && -f "${AGENT_DIR}/PTZ.json" ]]; then
    echo "[INFO] Found Agent DVR at ${AGENT_DIR}"
    AGENT_SVC=""
    for svc in AgentDVR Agent; do
        if systemctl list-unit-files "${svc}.service" --no-legend 2>/dev/null | grep -q "^${svc}.service"; then
            AGENT_SVC="$svc"
            break
        fi
    done

    AGENT_WAS_RUNNING=0
    if [[ -n "$AGENT_SVC" ]] && systemctl is-active --quiet "${AGENT_SVC}"; then
        echo "[INFO] Stopping ${AGENT_SVC} service..."
        systemctl stop "${AGENT_SVC}"
        AGENT_WAS_RUNNING=1
    fi
    if pgrep -x Agent >/dev/null 2>&1; then
        echo "[INFO] Stopping standalone Agent process(es)..."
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

    if [[ -n "$AGENT_SVC" && "$AGENT_WAS_RUNNING" -eq 1 ]]; then
        echo "[INFO] Starting ${AGENT_SVC} service..."
        systemctl start "${AGENT_SVC}"
        echo "[OK] ${AGENT_SVC} service started."
    else
        echo "[INFO] Please restart Agent DVR to reload PTZ.json."
    fi
else
    echo "[INFO] Agent DVR directory not found locally (use --agent-dir DIR if installed elsewhere)."
    echo "[INFO] The PTZ bridge is running at ${BRIDGE_URL}."
fi

echo "[DONE] Vaddio ConferenceSHOT AV PTZ bridge installed successfully."
