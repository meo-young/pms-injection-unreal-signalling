[CmdletBinding()]
param(
    [string]$ServerRoot = "",
    [string]$LogRoot = ""
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

if (-not $ServerRoot) {
    $defaultServerRoot = Join-Path $PSScriptRoot "SignallingWebServer"
    $ServerRoot = [System.IO.Path]::GetFullPath($defaultServerRoot)
}

if (-not $LogRoot) {
    $LogRoot = Join-Path $ServerRoot "logs\supervisor"
}

$supervisorStatePath = Join-Path $LogRoot "supervisor.json"
$currentStatusPath = Join-Path $LogRoot "current-status.json"
$eventLogPath = Join-Path $LogRoot "supervisor-events.jsonl"

if (-not (Test-Path -LiteralPath $supervisorStatePath)) {
    Write-Host "실행 중인 시그널링 서버 감시 실행기를 찾지 못했습니다."
    exit 0
}

$supervisorState = Get-Content -Raw -LiteralPath $supervisorStatePath | ConvertFrom-Json
$supervisorPid = [int]$supervisorState.supervisorPid
$nodePid = 0
$launcherPid = 0

if (Test-Path -LiteralPath $currentStatusPath) {
    try {
        $currentStatus = Get-Content -Raw -LiteralPath $currentStatusPath | ConvertFrom-Json
        $nodePid = [int]$currentStatus.nodePid
        if ($currentStatus.PSObject.Properties.Name -contains "launcherPid") {
            $launcherPid = [int]$currentStatus.launcherPid
        }
    }
    catch {
        $nodePid = 0
    }
}

$record = [ordered]@{
    timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss.fff")
    event = "stopRequested"
    requestedByPid = $PID
    supervisorPid = $supervisorPid
    launcherPid = $launcherPid
    nodePid = $nodePid
}
$encoding = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::AppendAllText(
    $eventLogPath,
    ($record | ConvertTo-Json -Compress) + [Environment]::NewLine,
    $encoding)

# 감시 실행기를 먼저 종료해야 자식 Node 프로세스가 다시 시작되지 않습니다.
Stop-Process -Id $supervisorPid -Force -ErrorAction SilentlyContinue
if ($launcherPid -gt 0) {
    Stop-Process -Id $launcherPid -Force -ErrorAction SilentlyContinue
}
if ($nodePid -gt 0) {
    Stop-Process -Id $nodePid -Force -ErrorAction SilentlyContinue
}

Remove-Item -LiteralPath $supervisorStatePath -Force -ErrorAction SilentlyContinue
Write-Host "시그널링 서버 감시 실행기와 Node 프로세스를 종료했습니다."
