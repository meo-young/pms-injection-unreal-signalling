# Signalling Server Supervisor

Pixel Streaming 시그널링 서버의 표준 출력, 표준 오류, 종료 코드와 프로세스 상태를 보존하고 Node 프로세스가 종료되면 자동으로 다시 시작합니다.

Wilbur는 기본적으로 `log_level_file=debug`, `log_level_console=debug`, `console_messages=verbose`로 실행됩니다. 이는 다음 수동 실행 명령의 상세 로그 옵션과 같습니다.

```powershell
npm start -- --log_level_file debug --log_level_console debug --console_messages verbose --log_folder logs
```

## 실행

`SignallingServer` 루트의 `Start-SignallingServerSupervisor.cmd`를 실행합니다. 콘솔 창에 Wilbur의 stdout/stderr가 실시간으로 표시되며 같은 내용이 실행별 로그 파일에도 저장됩니다. PowerShell 시작 및 종료 스크립트와 서버 파일은 `Package` 폴더에 두며 기본 서버 위치는 다음 경로입니다.

```text
SignallingServer\Package\SignallingWebServer
```

최초 실행 시 Node.js, 의존성, 웹 프런트엔드 또는 시그널링 서버 빌드 결과가 없으면 `platform_scripts\cmd\setup.bat`을 자동으로 실행하고 `dist\index.js`를 빌드합니다. 설치와 빌드가 모두 완료된 뒤 Supervisor가 서버를 시작합니다. 이후 실행에서는 준비된 파일을 그대로 사용합니다.

다른 위치를 사용하는 경우 다음과 같이 지정할 수 있습니다.

```powershell
.\Package\Start-SignallingServerSupervisor.ps1 -ServerRoot "D:\PixelStreamingInfrastructure\SignallingWebServer"
```

중지할 때는 `Package\Stop-SignallingServerSupervisor.cmd`를 실행합니다. 감시 실행기를 먼저 종료한 다음 현재 Node 프로세스를 종료하므로 자동 재시작이 발생하지 않습니다.

창을 표시하지 않고 실행해야 할 때는 PowerShell 스크립트를 `-ShowConsole` 없이 직접 실행합니다.

## 진단 로그

기본 로그 위치는 시그널링 서버의 `logs\supervisor`입니다.

- `supervisor-events.jsonl`: 감시 실행기 시작, 자식 프로세스 시작·종료, 재시작 예약 기록
- `current-status.json`: PID, CPU, 메모리, 핸들, TCP 연결과 포트 소유 상태의 최신 스냅샷
- `runs\<실행 시각>\stdout.log`: 해당 실행의 콘솔 표준 출력
- `runs\<실행 시각>\stderr.log`: 해당 실행의 콘솔 표준 오류
- `runs\<실행 시각>\exit.json`: 종료 코드, 실행 시간, stdout/stderr 경로와 줄 수
- `wilbur\server-<날짜>.log`: Wilbur가 생성하는 구조화 로그

30초 안에 반복 종료되면 재시작 간격을 지수적으로 늘리며 최대 60초로 제한합니다. 기본적으로 재시작 횟수 제한은 없습니다.

## 주요 옵션

```powershell
# 상태 기록 간격과 재시작 기본 대기 시간 조정
.\Package\Start-SignallingServerSupervisor.ps1 -HealthIntervalSeconds 5 -RestartDelaySeconds 3

# 고정 공인 IP 또는 별도 TURN 서버 사용
.\Package\Start-SignallingServerSupervisor.ps1 -PublicIp "203.0.113.10"
.\Package\Start-SignallingServerSupervisor.ps1 -TurnServer "203.0.113.10:19303"

# TURN을 사용하지 않고 STUN만 사용
.\Package\Start-SignallingServerSupervisor.ps1 -DisableTurn
```

공인 IP를 지정하지 않으면 시작할 때 `api.ipify.org`에서 조회합니다. 조회 실패 시 STUN만 사용하며, 실패 내용은 `supervisor-events.jsonl`에 기록합니다.

## 다른 컴퓨터에 배포

npm workspace가 생성한 Windows junction에는 현재 컴퓨터의 절대 경로가 저장됩니다. `Package` 폴더를 다른 경로나 다른 컴퓨터로 복사하기 전 다음 파일을 한 번 실행합니다.

```text
Prepare-SignallingServerPortablePackage.cmd
```

이 작업은 시그널링 런타임에 필요한 `Common`과 `Signalling` workspace 모듈의 빌드 결과를 `node_modules`에 실제 파일로 포함하고, 배포에 필요하지 않은 workspace junction을 제거합니다. 준비가 완료된 `Package` 폴더는 npm 재설치나 원본 컴퓨터의 절대 경로 없이 실행할 수 있습니다.

의존성을 다시 설치하거나 빌드 결과를 갱신한 경우 배포 전에 이 파일을 다시 실행합니다.
