<#
.SYNOPSIS
    Installs and configures the Vaddio ConferenceSHOT AV PTZ bridge for Agent DVR on Windows.

.DESCRIPTION
    1. Copies vaddio_ptz_bridge.py, ptz_entry_vaddio.json, README.md, and this script
       into C:\Program Files\Agent\VaddioPTZ\.
    2. Registers and starts the 'VaddioPTZBridge' Windows Scheduled Task (running as SYSTEM at startup).
    3. Stops the Agent DVR service, backs up and patches PTZ.json (adds Vaddio ConferenceSHOT AV, ID 275),
       backs up and configures Camera 1 in Media\XML\objects.json, and restarts the Agent DVR service.
#>

param(
    [string]$AgentDir = "C:\Program Files\Agent",
    [string]$InstallDir = "C:\Program Files\Agent\VaddioPTZ",
    [int]$CameraId = 1,
    [string]$BridgeUrlBase = "http://127.0.0.1:8765",
    [int]$BridgePort = 8765,
    [string]$TaskName = "VaddioPTZBridge"
)

$ErrorActionPreference = "Stop"

# Resolve a real Python 3 executable (skip Microsoft Store WindowsApps aliases which SYSTEM cannot execute)
$PythonExe = $null
foreach ($candidate in @(
    { & py -3.11 -c "import sys; print(sys.executable)" 2>$null },
    { & py -3.8 -c "import sys; print(sys.executable)" 2>$null },
    { & py -3 -c "import sys; print(sys.executable)" 2>$null },
    { (Get-Command python.exe -ErrorAction SilentlyContinue).Source }
)) {
    try {
        $res = (& $candidate | Select-Object -First 1)
        if ($res) { $res = $res.Trim() }
        if ($res -and (Test-Path $res) -and ($res -notmatch "WindowsApps")) {
            $PythonExe = $res
            break
        }
    } catch {}
}

if (-not $PythonExe) {
    throw "Python 3 executable not found. Please install Python 3."
}
Write-Host "[INFO] Using Python: $PythonExe"

# Ensure install directory and copy files if invoked from elsewhere
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if ($ScriptDir -and ($ScriptDir.TrimEnd('\') -ne $InstallDir.TrimEnd('\'))) {
    foreach ($f in @("vaddio_ptz_bridge.py", "ptz_entry_vaddio.json", "install_windows.ps1", "README.md")) {
        $src = Join-Path $ScriptDir $f
        if (Test-Path $src) {
            Copy-Item -Force $src (Join-Path $InstallDir $f)
        }
    }
}

$BridgeScript = Join-Path $InstallDir "vaddio_ptz_bridge.py"
$PtzEntryFile = Join-Path $InstallDir "ptz_entry_vaddio.json"
$PtzJsonFile  = Join-Path $AgentDir "PTZ.json"
$ObjectsFile  = Join-Path $AgentDir "Media\XML\objects.json"

if (-not (Test-Path $BridgeScript)) { throw "Missing $BridgeScript" }
if (-not (Test-Path $PtzEntryFile)) { throw "Missing $PtzEntryFile" }

# -------------------------------------------------------------------------
# 1. Stop any existing bridge task/process, register Scheduled Task, start it
# -------------------------------------------------------------------------
Write-Host "[INFO] Configuring Scheduled Task '$TaskName'..."
try { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue } catch {}
Get-CimInstance Win32_Process -Filter "Name LIKE 'python%'" |
    Where-Object { $_.CommandLine -like "*vaddio_ptz_bridge.py*" } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

$Action = New-ScheduledTaskAction -Execute $PythonExe -Argument "`"$BridgeScript`"" -WorkingDirectory $InstallDir
$Trigger = New-ScheduledTaskTrigger -AtStartup
$Principal = New-ScheduledTaskPrincipal -UserId "NT AUTHORITY\SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$Settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Seconds 0) `
    -RestartCount 999 `
    -RestartInterval (New-TimeSpan -Minutes 1)

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $Action `
    -Trigger $Trigger `
    -Principal $Principal `
    -Settings $Settings `
    -Description "HTTP-to-Telnet PTZ bridge for Vaddio ConferenceSHOT AV (Agent DVR)" `
    -Force | Out-Null

Start-ScheduledTask -TaskName $TaskName
$healthy = $false
for ($i = 0; $i -lt 15; $i++) {
    Start-Sleep -Seconds 1
    try {
        $health = Invoke-RestMethod -Uri "$BridgeUrlBase/health" -TimeoutSec 2
        Write-Host "[OK] Bridge health check passed: $($health | ConvertTo-Json -Compress)"
        $healthy = $true
        break
    } catch {}
}
if (-not $healthy) {
    Write-Warning "Bridge health check did not respond within 15s (check $InstallDir\bridge.log)."
}

# -------------------------------------------------------------------------
# 2. Stop Agent DVR (service AND any standalone Agent.exe), patch JSONs, restart
# -------------------------------------------------------------------------
$AgentSvc = Get-Service -Name "Agent" -ErrorAction SilentlyContinue
if ($AgentSvc -and $AgentSvc.Status -eq "Running") {
    Write-Host "[INFO] Stopping Agent DVR service..."
    Stop-Service -Name "Agent" -Force
    $AgentSvc.WaitForStatus("Stopped", (New-TimeSpan -Seconds 30))
}
$RunningAgent = Get-Process -Name "Agent" -ErrorAction SilentlyContinue
if ($RunningAgent) {
    Write-Host "[INFO] Stopping standalone Agent.exe process(es): $($RunningAgent.Id -join ', ')..."
    $RunningAgent | Stop-Process -Force
    Start-Sleep -Seconds 3
}

$Stamp = Get-Date -Format "yyyyMMdd_HHmmss"

# Patch PTZ.json using Python for exact JSON preservation
Copy-Item -Force $PtzJsonFile "$PtzJsonFile.bak_$Stamp"
$PatchPtzPy = @"
import json, sys
ptz_path, entry_path = sys.argv[1], sys.argv[2]
with open(ptz_path, 'r', encoding='utf-8-sig') as f:
    data = json.load(f)
with open(entry_path, 'r', encoding='utf-8') as f:
    entry = json.load(f)
cams = data.get('Camera', [])
replaced = False
for i, c in enumerate(cams):
    makes = c.get('Makes') or []
    is_vaddio = any(m.get('Name') == 'Vaddio' and m.get('Model') == 'ConferenceSHOT AV' for m in makes)
    if str(c.get('id')) == str(entry['id']) or is_vaddio:
        cams[i] = entry
        replaced = True
        break
if not replaced:
    cams.append(entry)
data['Camera'] = cams
with open(ptz_path, 'w', encoding='utf-8') as f:
    json.dump(data, f, indent=2)
print('PTZ.json updated (replaced=' + str(replaced) + ', id=' + str(entry['id']) + ')')
"@
& $PythonExe -c $PatchPtzPy $PtzJsonFile $PtzEntryFile

# Patch objects.json for the target CameraId
Copy-Item -Force $ObjectsFile "$ObjectsFile.bak_$Stamp"
$PatchObjPy = @'
import json, sys
obj_path, cam_id, ptz_id, url_base, port = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4], int(sys.argv[5])
with open(obj_path, 'r', encoding='utf-8-sig') as f:
    data = json.load(f)
found = False
for cam in data.get('cameras', []):
    if int(cam.get('id', -1)) == cam_id:
        cam['ptzprovider'] = 0
        cam['ptz'] = ptz_id
        settings = cam.setdefault('settings', {})
        settings['ptzurlbase'] = url_base
        settings['ptzport'] = port
        found = True
        print('Configured Camera ' + str(cam_id) + ' (' + str(cam.get('name')) + '): ptzprovider=0 (Network Camera), ptz=' + str(ptz_id) + ', ptzurlbase=' + url_base + ', ptzport=' + str(port))
        break
if not found:
    raise SystemExit('Camera ID ' + str(cam_id) + ' not found in objects.json')
with open(obj_path, 'w', encoding='utf-8') as f:
    json.dump(data, f, indent=2)
'@
& $PythonExe -c $PatchObjPy $ObjectsFile $CameraId 275 $BridgeUrlBase $BridgePort

if ($AgentSvc) {
    Write-Host "[INFO] Starting Agent DVR service..."
    Start-Service -Name "Agent"
    $AgentSvc.WaitForStatus("Running", (New-TimeSpan -Seconds 30))
    Write-Host "[OK] Agent DVR service is running."
}

Write-Host "[DONE] Vaddio ConferenceSHOT AV PTZ control installed successfully."
