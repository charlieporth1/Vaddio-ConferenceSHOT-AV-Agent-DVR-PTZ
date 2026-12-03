# Agent DVR Vaddio ConferenceSHOT AV PTZ Control

This project enables **Agent DVR** (`desktop-ru7renf`, port `8090`) to control Pan, Tilt, Zoom, Home, and Presets on a **Vaddio ConferenceSHOT AV** camera (`vaddio-conferenceshot-av-d8-80-39-a9-68-08.lan`) over its Telnet CLI (port `23`).

## How It Works

1. **`vaddio_ptz_bridge.py`** runs locally on the Agent DVR host (`http://127.0.0.1:8765`) as a Windows Scheduled Task (`VaddioPTZBridge`) under `SYSTEM`, starting automatically at boot.
2. It maintains a persistent, thread-safe, auto-reconnecting Telnet session to the Vaddio ConferenceSHOT AV (`port 23`), keeping PTZ button response times fast (< 50 ms).
3. **`ptz_entry_vaddio.json`** is merged into Agent DVR's `C:\Program Files\Agent\PTZ.json` as **Vaddio – ConferenceSHOT AV** (`id: "275"`).
4. **Camera 1** in Agent DVR is configured to use the `Vaddio: ConferenceSHOT AV` PTZ profile with PTZ URL Base `http://127.0.0.1:8765` and port `8765`.

## Files

- [`vaddio_ptz_bridge.py`](vaddio_ptz_bridge.py) — Lightweight Python 3 HTTP-to-Telnet PTZ bridge (stdlib only, no third-party dependencies). Credentials and speeds are configurable at the top of the script or via environment variables.
- [`ptz_entry_vaddio.json`](ptz_entry_vaddio.json) — Agent DVR `PTZ.json` camera definition (`Vaddio / ConferenceSHOT AV`, ID `275`).
- [`install_windows.ps1`](install_windows.ps1) — Idempotent Windows installer (Scheduled Task + `PTZ.json` & `objects.json` patch + Agent DVR restart).
- [`install_linux.sh`](install_linux.sh) — Idempotent Linux installer (`systemd` service + `PTZ.json` & `objects.json` patch + Agent DVR restart).
- [`install_macos.sh`](install_macos.sh) — Idempotent macOS installer (`launchd` LaunchAgent/LaunchDaemon + `PTZ.json` & `objects.json` patch + Agent DVR restart).

## Configuration / Credentials

Edit the top of `vaddio_ptz_bridge.py` (or set environment variables):

| Setting | Default | Description |
| --- | --- | --- |
| `VADDIO_HOST` | `vaddio-conferenceshot-av-d8-80-39-a9-68-08.lan` | Camera hostname or IP |
| `VADDIO_PORT` | `23` | Vaddio Telnet CLI port |
| `VADDIO_USER` | `admin` | Vaddio admin username |
| `VADDIO_PASS` | `password` | Vaddio admin password |
| `BRIDGE_HOST` | `127.0.0.1` | Local HTTP bind address |
| `BRIDGE_PORT` | `8765` | Local HTTP listen port |
| `VADDIO_PAN_SPEED` | `10` | Default pan speed (`1`–`24`) |
| `VADDIO_TILT_SPEED` | `8` | Default tilt speed (`1`–`20`) |
| `VADDIO_ZOOM_SPEED` | `3` | Default zoom speed (`1`–`7`) |

## HTTP Bridge Endpoints

- `GET http://127.0.0.1:8765/health` — Bridge health check
- `GET http://127.0.0.1:8765/status` — Query camera standby & PTZ position
- `GET http://127.0.0.1:8765/ptz?action=left|right|up|down|left_up|right_up|left_down|right_down|stop|zoom_in|zoom_out|home|standby_on|standby_off|recalibrate`
- `GET http://127.0.0.1:8765/ptz?action=preset_recall&preset=1` (presets `1`–`16`)
- `GET http://127.0.0.1:8765/ptz?action=preset_store&preset=1` (presets `1`–`16`)

## Deployment

### Windows (Agent DVR Host)

Run from an elevated PowerShell prompt:

```powershell
powershell -ExecutionPolicy Bypass -File "C:\Program Files\Agent\VaddioPTZ\install_windows.ps1"
```

### Linux (systemd)

```bash
sudo ./install_linux.sh
# Or with custom options:
sudo ./install_linux.sh --agent-dir /opt/AgentDVR --camera-id 1 --host vaddio-conferenceshot-av-d8-80-39-a9-68-08.lan --user admin --pass password
# Uninstall:
sudo ./install_linux.sh --uninstall
```

### macOS (launchd)

```bash
# User LaunchAgent (starts at login, no sudo needed):
./install_macos.sh
# System LaunchDaemon (starts at boot):
sudo ./install_macos.sh
# Uninstall:
./install_macos.sh --uninstall
```

## Troubleshooting

- **Bridge logs:** `C:\Program Files\Agent\VaddioPTZ\bridge.log`
- **Check scheduled task:** `Get-ScheduledTask -TaskName VaddioPTZBridge | Get-ScheduledTaskInfo`
- **Test bridge locally on Agent DVR host:** `Invoke-RestMethod http://127.0.0.1:8765/health`
- **If tilt returns `exception calling motors function`:** Trigger **Recalibrate Motors** from Agent DVR's PTZ Extended Commands (or `http://127.0.0.1:8765/ptz?action=recalibrate`).
