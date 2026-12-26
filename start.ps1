# 一键在当前终端启动 Neo Limbus 开发期后端 / 前端。
# 用法：
#   pwsh -NoProfile -File start.ps1                 # 后端（后台隐藏进程）+ 前端（当前终端）
#   pwsh -NoProfile -File start.ps1 -BackendOnly    # 只在当前终端前台启动后端
#   pwsh -NoProfile -File start.ps1 -FrontendOnly   # 只在当前终端前台启动前端
#   pwsh -NoProfile -File start.ps1 -Build          # 先编 backend/viewer 再启动
# 后端默认监听 127.0.0.1:60815（与 UI 更新/拟人化 API 默认地址一致）；若已有实例在运行则直接复用。
param(
  [int]$Port = 60815,
  [string]$Game = 'games/limbus',
  [switch]$Build,
  [switch]$BackendOnly,
  [switch]$FrontendOnly
)

$ErrorActionPreference = 'Stop'

if ($BackendOnly -and $FrontendOnly) {
  throw '不能同时指定 -BackendOnly 与 -FrontendOnly'
}

$root = (Resolve-Path $PSScriptRoot).Path
$uiDir = Join-Path $root 'ui'
$serverExe = Join-Path $root 'zig-out\bin\limbus-automation-server.exe'
$addr = "127.0.0.1:$Port"

function Test-BackendRunning([string]$listenAddr) {
  try {
    $resp = Invoke-WebRequest -UseBasicParsing -Uri "http://$listenAddr/api/version" -TimeoutSec 1
    return $resp.StatusCode -eq 200
  } catch {
    return $false
  }
}

function Quote-WinArg([string]$value) {
  if ($value -notmatch '[\s"]') { return $value }
  return '"' + ($value -replace '"', '\"') + '"'
}

function Get-ServerArguments {
  return @('--port', [string]$Port, '--game', $Game)
}

function Ensure-BackendBuilt {
  if ($Build -or -not (Test-Path $serverExe)) {
    Write-Host '[build] 构建 Neo Limbus (ReleaseFast)...'
    Push-Location $root
    try {
      & zig build -Doptimize=ReleaseFast
      if ($LASTEXITCODE -ne 0) { throw "zig build 失败 (exit $LASTEXITCODE)" }
    } finally {
      Pop-Location
    }
  }
  if (-not (Test-Path $serverExe)) { throw "后端不存在: $serverExe" }
}

function Resolve-Nsh {
  $nshCmd = Get-Command nsh -ErrorAction SilentlyContinue
  if (-not $nshCmd) { throw '未找到 nsh 命令，请先安装 NSH 并确认在 PATH 中' }
  if (-not (Test-Path (Join-Path $uiDir 'App.tsx'))) { throw "前端目录不完整: $uiDir" }
  return $nshCmd.Source
}

function Start-BackendHidden {
  $logDir = Join-Path $root 'zig-out\bin\logs'
  New-Item -ItemType Directory -Force -Path $logDir | Out-Null
  $outLog = Join-Path $logDir 'server-console.out.log'
  $errLog = Join-Path $logDir 'server-console.err.log'
  $argLine = (Get-ServerArguments | ForEach-Object { Quote-WinArg $_ }) -join ' '
  $proc = Start-Process -FilePath $serverExe -ArgumentList $argLine -WorkingDirectory $root `
    -WindowStyle Hidden -PassThru -RedirectStandardOutput $outLog -RedirectStandardError $errLog
  return @{ Proc = $proc; OutLog = $outLog; ErrLog = $errLog }
}

$needBackend = -not $FrontendOnly
$needFrontend = -not $BackendOnly

if ($BackendOnly) {
  if (Test-BackendRunning $addr) {
    Write-Host "[backend] 检测到已有后端在运行，直接复用: http://$addr"
    exit 0
  }
  Ensure-BackendBuilt
  Write-Host "[backend] 当前终端启动: http://$addr"
  $serverArgs = Get-ServerArguments
  & $serverExe @serverArgs
  exit $LASTEXITCODE
}

$backendProc = $null
$backendLogs = $null
$exitCode = 0

try {
  if ($needBackend) {
    if (Test-BackendRunning $addr) {
      Write-Host "[backend] 检测到已有后端在运行，直接复用: http://$addr"
    } else {
      Ensure-BackendBuilt
      $started = Start-BackendHidden
      $backendProc = $started.Proc
      $backendLogs = $started
      Write-Host "[backend] 已在后台启动 (PID $($backendProc.Id)): http://$addr"
      Write-Host "          控制台日志: $($backendLogs.OutLog) / $($backendLogs.ErrLog)"
      $ready = $false
      for ($i = 0; $i -lt 50; $i++) {
        Start-Sleep -Milliseconds 200
        if (Test-BackendRunning $addr) { $ready = $true; break }
        if ($backendProc.HasExited) { break }
      }
      if (-not $ready) {
        Write-Host '[backend] 未能就绪，stderr 尾部：' -ForegroundColor Yellow
        if (Test-Path $backendLogs.ErrLog) { Get-Content $backendLogs.ErrLog -Tail 20 | ForEach-Object { Write-Host $_ } }
        throw "后端未响应 http://$addr/api/version（端口被占用时 server 会顺延端口，请检查日志）"
      }
    }
  }

  if ($needFrontend) {
    $nshExe = Resolve-Nsh
    Push-Location $uiDir
    try {
      Write-Host "[frontend] 当前终端启动: nsh run . (cwd=$uiDir)"
      & $nshExe run .
      $exitCode = $LASTEXITCODE
    } finally {
      Pop-Location
    }
  }
} finally {
  if ($backendProc -and -not $backendProc.HasExited) {
    Write-Host "[backend] 停止本次启动的后端进程 (PID $($backendProc.Id))"
    Stop-Process -Id $backendProc.Id -Force -ErrorAction SilentlyContinue
  }
}

exit $exitCode
