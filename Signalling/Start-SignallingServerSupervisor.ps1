[CmdletBinding()]
param(
    [string]$ServerRoot = "",
    [string]$LogRoot = "",
    [string]$PublicIp = "",
    [string]$StunServer = "stun.l.google.com:19302",
    [string]$TurnServer = "",
    [string]$TurnUsername = "PixelStreamingUser",
    [string]$TurnCredential = "AnotherTURNintheroad",
    [int]$PlayerPort = 80,
    [int]$StreamerPort = 8888,
    [int]$SfuPort = 8889,
    [ValidateRange(1, 300)]
    [int]$HealthIntervalSeconds = 10,
    [ValidateRange(1, 300)]
    [int]$RestartDelaySeconds = 3,
    [ValidateRange(0, 1000000)]
    [int]$MaxRestartCount = 0,
    [switch]$DisableTurn,
    [switch]$ShowConsole
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Value
    )

    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Value, $encoding)
}

function Write-JsonFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [object]$Value
    )

    Write-Utf8NoBom -Path $Path -Value ($Value | ConvertTo-Json -Depth 12)
}

function Add-SupervisorEvent {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Event,
        [hashtable]$Data = @{}
    )

    $record = [ordered]@{
        timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss.fff")
        event = $Event
        supervisorPid = $PID
    }
    foreach ($key in $Data.Keys) {
        $record[$key] = $Data[$key]
    }

    $line = ($record | ConvertTo-Json -Compress -Depth 12) + [Environment]::NewLine
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::AppendAllText($script:EventLogPath, $line, $encoding)
}

function Resolve-PublicIp {
    if ($PublicIp) {
        return $PublicIp
    }

    try {
        $detected = [string](Invoke-RestMethod -Uri "https://api.ipify.org" -TimeoutSec 5)
        $parsedAddress = $null
        if ([System.Net.IPAddress]::TryParse($detected.Trim(), [ref]$parsedAddress)) {
            return $detected.Trim()
        }
    }
    catch {
        Add-SupervisorEvent -Event "publicIpDetectionFailed" -Data @{
            message = $_.Exception.Message
        }
    }

    return ""
}

function Get-PortState {
    param(
        [Parameter(Mandatory = $true)][int]$ProcessId,
        [Parameter(Mandatory = $true)][int]$Port
    )

    try {
        $listeners = @(Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction Stop)
        return [ordered]@{
            listening = ($listeners.Count -gt 0)
            ownedByChild = (@($listeners | Where-Object { $_.OwningProcess -eq $ProcessId }).Count -gt 0)
            owningPids = @($listeners | Select-Object -ExpandProperty OwningProcess -Unique)
        }
    }
    catch {
        return [ordered]@{
            listening = $false
            ownedByChild = $false
            owningPids = @()
        }
    }
}

function Get-ChildSnapshot {
    param([Parameter(Mandatory = $true)][System.Diagnostics.Process]$Process)

    try {
        $Process.Refresh()
        $establishedConnections = @(
            Get-NetTCPConnection -OwningProcess $Process.Id -State Established -ErrorAction SilentlyContinue
        ).Count

        return [ordered]@{
            timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss.fff")
            state = "running"
            supervisorPid = $PID
            nodePid = $Process.Id
            startTime = $Process.StartTime.ToString("yyyy-MM-dd HH:mm:ss.fff")
            responding = $Process.Responding
            cpuSeconds = [math]::Round($Process.TotalProcessorTime.TotalSeconds, 3)
            workingSetMb = [math]::Round($Process.WorkingSet64 / 1MB, 2)
            privateMemoryMb = [math]::Round($Process.PrivateMemorySize64 / 1MB, 2)
            handleCount = $Process.HandleCount
            establishedTcpConnections = $establishedConnections
            ports = [ordered]@{
                player = Get-PortState -ProcessId $Process.Id -Port $PlayerPort
                streamer = Get-PortState -ProcessId $Process.Id -Port $StreamerPort
                sfu = Get-PortState -ProcessId $Process.Id -Port $SfuPort
            }
        }
    }
    catch {
        return [ordered]@{
            timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss.fff")
            state = "snapshotFailed"
            supervisorPid = $PID
            nodePid = $Process.Id
            message = $_.Exception.Message
        }
    }
}

function Get-LogTail {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$LineCount = 40
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return @()
    }

    return @(Get-Content -LiteralPath $Path -Tail $LineCount -ErrorAction SilentlyContinue)
}

function Open-SharedLogReader {
    param([Parameter(Mandatory = $true)][string]$Path)

    $stream = [System.IO.File]::Open(
        $Path,
        [System.IO.FileMode]::Open,
        [System.IO.FileAccess]::Read,
        [System.IO.FileShare]::ReadWrite)
    return New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8, $true)
}

function Write-PendingConsoleLines {
    param(
        [System.IO.StreamReader]$Reader,
        [System.ConsoleColor]$Color = [System.ConsoleColor]::Gray
    )

    if (-not $Reader) {
        return
    }

    while (-not $Reader.EndOfStream) {
        $line = $Reader.ReadLine()
        if ($null -ne $line) {
            Write-Host $line -ForegroundColor $Color
        }
    }
}

function Find-NodeChildProcess {
    param(
        [Parameter(Mandatory = $true)][int]$ParentProcessId,
        [int]$TimeoutSeconds = 10
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        $children = @(
            Get-CimInstance Win32_Process -Filter "ParentProcessId = $ParentProcessId" -ErrorAction SilentlyContinue
        )
        $node = $children | Where-Object { $_.Name -eq "node.exe" } | Select-Object -First 1
        if ($node) {
            return Get-Process -Id ([int]$node.ProcessId) -ErrorAction SilentlyContinue
        }

        Start-Sleep -Milliseconds 100
    } while ((Get-Date) -lt $deadline)

    return $null
}

if (-not $ServerRoot) {
    $defaultServerRoot = Join-Path $PSScriptRoot "SignallingWebServer"
    $ServerRoot = [System.IO.Path]::GetFullPath($defaultServerRoot)
}
else {
    $ServerRoot = [System.IO.Path]::GetFullPath($ServerRoot)
}

$nodePath = Join-Path $ServerRoot "platform_scripts\cmd\node\node.exe"
$npmPath = Join-Path $ServerRoot "platform_scripts\cmd\node\npm.cmd"
$setupPath = Join-Path $ServerRoot "platform_scripts\cmd\setup.bat"
$entryPointPath = Join-Path $ServerRoot "dist\index.js"
$httpRoot = Join-Path $ServerRoot "www"

$missingRuntimePaths = @(@($nodePath, $entryPointPath, $httpRoot) | Where-Object { -not (Test-Path -LiteralPath $_) })
if ($missingRuntimePaths.Count -gt 0) {
    if (-not (Test-Path -LiteralPath $setupPath -PathType Leaf)) {
        throw "시그널링 서버 초기 설치 파일을 찾을 수 없습니다: $setupPath"
    }

    Write-Host "시그널링 서버가 준비되지 않아 최초 설치와 빌드를 시작합니다." -ForegroundColor Yellow
    $setupArguments = @()
    $nodeModulesPath = Join-Path $ServerRoot "node_modules"
    if (-not (Test-Path -LiteralPath $nodeModulesPath -PathType Container)) {
        $setupArguments += "--deps"
    }

    $previousContinue = [Environment]::GetEnvironmentVariable("CONTINUE", "Process")
    [Environment]::SetEnvironmentVariable("CONTINUE", "1", "Process")
    Push-Location $ServerRoot
    try {
        & $setupPath @setupArguments
        $setupExitCode = $LASTEXITCODE
    }
    finally {
        Pop-Location
        [Environment]::SetEnvironmentVariable("CONTINUE", $previousContinue, "Process")
    }

    if ($setupExitCode -ne 0) {
        throw "시그널링 서버 최초 설치에 실패했습니다. 종료 코드: $setupExitCode"
    }

    if (-not (Test-Path -LiteralPath $nodePath -PathType Leaf)) {
        throw "시그널링 서버 최초 설치 후 Node.js 실행 파일을 찾을 수 없습니다: $nodePath"
    }

    if (-not (Test-Path -LiteralPath $entryPointPath -PathType Leaf)) {
        if (-not (Test-Path -LiteralPath $npmPath -PathType Leaf)) {
            throw "시그널링 서버 빌드에 필요한 npm 실행 파일을 찾을 수 없습니다: $npmPath"
        }

        Write-Host "시그널링 서버 실행 파일을 빌드합니다." -ForegroundColor Yellow
        Push-Location $ServerRoot
        try {
            & $npmPath run build
            $buildExitCode = $LASTEXITCODE
        }
        finally {
            Pop-Location
        }

        if ($buildExitCode -ne 0) {
            throw "시그널링 서버 빌드에 실패했습니다. 종료 코드: $buildExitCode"
        }
    }

    Write-Host "시그널링 서버 최초 설치와 빌드가 완료되었습니다." -ForegroundColor Green
}

foreach ($requiredPath in @($ServerRoot, $nodePath, $entryPointPath, $httpRoot)) {
    if (-not (Test-Path -LiteralPath $requiredPath)) {
        throw "필수 경로를 찾을 수 없습니다: $requiredPath"
    }
}

if (-not $LogRoot) {
    $LogRoot = Join-Path $ServerRoot "logs\supervisor"
}
else {
    $LogRoot = [System.IO.Path]::GetFullPath($LogRoot)
}

$runtimeRoot = Join-Path $LogRoot "runtime"
$runsRoot = Join-Path $LogRoot "runs"
$wilburLogRoot = Join-Path $LogRoot "wilbur"
New-Item -ItemType Directory -Path $runtimeRoot, $runsRoot, $wilburLogRoot -Force | Out-Null

$script:EventLogPath = Join-Path $LogRoot "supervisor-events.jsonl"
$supervisorStatePath = Join-Path $LogRoot "supervisor.json"
$currentStatusPath = Join-Path $LogRoot "current-status.json"

if (Test-Path -LiteralPath $supervisorStatePath) {
    try {
        $existingState = Get-Content -Raw -LiteralPath $supervisorStatePath | ConvertFrom-Json
        $existingProcess = Get-Process -Id ([int]$existingState.supervisorPid) -ErrorAction SilentlyContinue
        if ($existingProcess) {
            throw "시그널링 서버 감시 실행기가 이미 동작 중입니다. PID=$($existingState.supervisorPid)"
        }
    }
    catch [System.Management.Automation.RuntimeException] {
        throw
    }
    catch {
        # 손상되었거나 오래된 상태 파일은 아래에서 새 상태로 덮어씁니다.
    }
}

$detectedPublicIp = Resolve-PublicIp
if (-not $DisableTurn -and -not $TurnServer -and $detectedPublicIp) {
    $TurnServer = "$detectedPublicIp`:19303"
}

$iceUrls = @()
if ($StunServer) {
    $iceUrls += if ($StunServer.StartsWith("stun:")) { $StunServer } else { "stun:$StunServer" }
}
if (-not $DisableTurn -and $TurnServer) {
    $iceUrls += if ($TurnServer.StartsWith("turn:")) { $TurnServer } else { "turn:$TurnServer" }
}

$iceServer = [ordered]@{ urls = $iceUrls }
if (-not $DisableTurn -and $TurnServer) {
    $iceServer.username = $TurnUsername
    $iceServer.credential = $TurnCredential
}

$peerOptionsPath = Join-Path $runtimeRoot "peer-options.json"
$runtimeConfigPath = Join-Path $runtimeRoot "signalling-config.json"
Write-JsonFile -Path $peerOptionsPath -Value ([ordered]@{ iceServers = @($iceServer) })
Write-JsonFile -Path $runtimeConfigPath -Value ([ordered]@{
    log_folder = $wilburLogRoot
    log_level_console = "debug"
    log_level_file = "debug"
    console_messages = "verbose"
    streamer_port = [string]$StreamerPort
    player_port = [string]$PlayerPort
    sfu_port = [string]$SfuPort
    serve = $true
    http_root = $httpRoot
    homepage = "player.html"
    https = $false
    https_redirect = $true
    peer_options_file = $peerOptionsPath
    log_config = $true
    stdin = $false
})

Write-JsonFile -Path $supervisorStatePath -Value ([ordered]@{
    supervisorPid = $PID
    startedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss.fff")
    serverRoot = $ServerRoot
    logRoot = $LogRoot
    runtimeConfig = $runtimeConfigPath
})

Add-SupervisorEvent -Event "supervisorStarted" -Data @{
    serverRoot = $ServerRoot
    logRoot = $LogRoot
    publicIp = $detectedPublicIp
    playerPort = $PlayerPort
    streamerPort = $StreamerPort
    sfuPort = $SfuPort
    autoRestart = $true
    showConsole = [bool]$ShowConsole
}

if ($ShowConsole) {
    Write-Host "Signalling Server Supervisor" -ForegroundColor Cyan
    Write-Host "Supervisor PID: $PID"
    Write-Host "Log directory: $LogRoot"
    Write-Host "Close with Stop-SignallingServerSupervisor.cmd or Ctrl+C." -ForegroundColor Yellow
    Write-Host ""
}

$restartCount = 0
$rapidExitCount = 0
$childProcess = $null
$launcherProcess = $null
$stdoutReader = $null
$stderrReader = $null

try {
    while ($true) {
        $runStartedAt = Get-Date
        $runId = $runStartedAt.ToString("yyyyMMdd_HHmmss_fff")
        $runDirectory = Join-Path $runsRoot $runId
        New-Item -ItemType Directory -Path $runDirectory -Force | Out-Null

        $stdoutPath = Join-Path $runDirectory "stdout.log"
        $stderrPath = Join-Path $runDirectory "stderr.log"
        $exitPath = Join-Path $runDirectory "exit.json"
        $exitCodePath = Join-Path $runDirectory "exit-code.txt"
        $launcherPath = Join-Path $runDirectory "launch.cmd"

        Write-Utf8NoBom -Path $stdoutPath -Value ""
        Write-Utf8NoBom -Path $stderrPath -Value ""

        $launcherContent = @"
@echo off
cd /d "$ServerRoot"
"$nodePath" "$entryPointPath" --config_file "$runtimeConfigPath" 1>>"$stdoutPath" 2>>"$stderrPath"
set NODE_EXIT_CODE=%ERRORLEVEL%
>"$exitCodePath" echo %NODE_EXIT_CODE%
exit /b %NODE_EXIT_CODE%
"@
        Write-Utf8NoBom -Path $launcherPath -Value $launcherContent

        $launcherArgument = '/d /s /c ""' + $launcherPath + '""'
        $launcherStartParameters = @{
            FilePath = "$env:SystemRoot\System32\cmd.exe"
            ArgumentList = $launcherArgument
            WorkingDirectory = $ServerRoot
            PassThru = $true
        }
        if ($ShowConsole) {
            $launcherStartParameters.NoNewWindow = $true
        }
        else {
            $launcherStartParameters.WindowStyle = "Hidden"
        }
        $launcherProcess = Start-Process @launcherStartParameters

        $childProcess = Find-NodeChildProcess -ParentProcessId $launcherProcess.Id
        if (-not $childProcess) {
            if (Get-Process -Id $launcherProcess.Id -ErrorAction SilentlyContinue) {
                Stop-Process -Id $launcherProcess.Id -Force -ErrorAction SilentlyContinue
            }
            throw "Node 자식 프로세스를 찾지 못했습니다. RunId=$runId"
        }

        $childPid = $childProcess.Id
        $launcherPid = $launcherProcess.Id

        if ($ShowConsole) {
            $stdoutReader = Open-SharedLogReader -Path $stdoutPath
            $stderrReader = Open-SharedLogReader -Path $stderrPath
        }

        Add-SupervisorEvent -Event "childStarted" -Data @{
            runId = $runId
            nodePid = $childPid
            launcherPid = $launcherPid
            restartCount = $restartCount
            stdoutPath = $stdoutPath
            stderrPath = $stderrPath
        }

        $nextHealthSnapshotAt = Get-Date
        while (Get-Process -Id $launcherPid -ErrorAction SilentlyContinue) {
            if ($ShowConsole) {
                Write-PendingConsoleLines -Reader $stdoutReader
                Write-PendingConsoleLines -Reader $stderrReader -Color Red
            }

            $now = Get-Date
            if ($now -ge $nextHealthSnapshotAt -and (Get-Process -Id $childPid -ErrorAction SilentlyContinue)) {
                $snapshot = Get-ChildSnapshot -Process $childProcess
                $snapshot.runId = $runId
                $snapshot.restartCount = $restartCount
                $snapshot.launcherPid = $launcherPid
                Write-JsonFile -Path $currentStatusPath -Value $snapshot
                $nextHealthSnapshotAt = $now.AddSeconds($HealthIntervalSeconds)
            }

            if ($ShowConsole) {
                Start-Sleep -Milliseconds 250
            }
            else {
                Start-Sleep -Seconds $HealthIntervalSeconds
            }
        }

        if ($ShowConsole) {
            Write-PendingConsoleLines -Reader $stdoutReader
            Write-PendingConsoleLines -Reader $stderrReader -Color Red
            $stdoutReader.Dispose()
            $stderrReader.Dispose()
            $stdoutReader = $null
            $stderrReader = $null
        }

        Add-SupervisorEvent -Event "childTerminationDetected" -Data @{
            runId = $runId
            nodePid = $childPid
            launcherPid = $launcherPid
        }

        $endedAt = Get-Date
        $runtimeSeconds = [math]::Round(($endedAt - $runStartedAt).TotalSeconds, 3)
        $exitCode = $null
        if (Test-Path -LiteralPath $exitCodePath) {
            $parsedExitCode = 0
            $rawExitCode = (Get-Content -Raw -LiteralPath $exitCodePath).Trim()
            if ([int]::TryParse($rawExitCode, [ref]$parsedExitCode)) {
                $exitCode = $parsedExitCode
            }
        }

        $classification = if ($null -eq $exitCode) {
            "launcherTerminatedWithoutExitCode"
        }
        elseif ($exitCode -eq 0) {
            "normalExit"
        }
        else {
            "nonZeroExit"
        }

        Add-SupervisorEvent -Event "exitCodeCaptured" -Data @{
            runId = $runId
            exitCode = $exitCode
            classification = $classification
        }

        $stdoutTail = Get-LogTail -Path $stdoutPath
        $stderrTail = Get-LogTail -Path $stderrPath
        Add-SupervisorEvent -Event "consoleLogsCaptured" -Data @{
            runId = $runId
            stdoutLineCount = @($stdoutTail).Count
            stderrLineCount = @($stderrTail).Count
        }

        $exitRecord = [ordered]@{
            runId = $runId
            supervisorPid = $PID
            nodePid = $childPid
            launcherPid = $launcherPid
            startedAt = $runStartedAt.ToString("yyyy-MM-dd HH:mm:ss.fff")
            endedAt = $endedAt.ToString("yyyy-MM-dd HH:mm:ss.fff")
            runtimeSeconds = $runtimeSeconds
            exitCode = $exitCode
            classification = $classification
            stdoutPath = $stdoutPath
            stderrPath = $stderrPath
            stdoutLineCount = @($stdoutTail).Count
            stderrLineCount = @($stderrTail).Count
        }
        Write-JsonFile -Path $exitPath -Value $exitRecord

        Add-SupervisorEvent -Event "childExited" -Data @{
            runId = $runId
            nodePid = $childPid
            launcherPid = $launcherPid
            runtimeSeconds = $runtimeSeconds
            exitCode = $exitCode
            classification = $classification
            exitRecordPath = $exitPath
        }

        $restartCount++
        if ($MaxRestartCount -gt 0 -and $restartCount -gt $MaxRestartCount) {
            Add-SupervisorEvent -Event "restartLimitReached" -Data @{
                restartCount = $restartCount
                maxRestartCount = $MaxRestartCount
            }
            break
        }

        if ($runtimeSeconds -lt 30) {
            $rapidExitCount++
        }
        else {
            $rapidExitCount = 0
        }

        $backoffMultiplier = [math]::Pow(2, [math]::Min($rapidExitCount, 5))
        $effectiveDelay = [int][math]::Min(60, $RestartDelaySeconds * $backoffMultiplier)
        Add-SupervisorEvent -Event "restartScheduled" -Data @{
            restartCount = $restartCount
            delaySeconds = $effectiveDelay
            rapidExitCount = $rapidExitCount
        }
        Start-Sleep -Seconds $effectiveDelay
    }
}
catch {
    Add-SupervisorEvent -Event "supervisorError" -Data @{
        message = $_.Exception.Message
        category = [string]$_.CategoryInfo.Category
        scriptStackTrace = $_.ScriptStackTrace
    }
    Write-Error -ErrorRecord $_
}
finally {
    if ($stdoutReader) {
        $stdoutReader.Dispose()
    }
    if ($stderrReader) {
        $stderrReader.Dispose()
    }
    if ($launcherProcess -and (Get-Process -Id $launcherProcess.Id -ErrorAction SilentlyContinue)) {
        Stop-Process -Id $launcherProcess.Id -Force -ErrorAction SilentlyContinue
    }
    if ($childProcess -and (Get-Process -Id $childProcess.Id -ErrorAction SilentlyContinue)) {
        Stop-Process -Id $childProcess.Id -Force -ErrorAction SilentlyContinue
    }

    Add-SupervisorEvent -Event "supervisorStopped" -Data @{
        restartCount = $restartCount
    }
    Remove-Item -LiteralPath $supervisorStatePath -Force -ErrorAction SilentlyContinue
}
