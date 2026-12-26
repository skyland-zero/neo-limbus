# Deploy neo-limbus-agent + embedded Limbus automation runtime to the public
# child-session folder (C:\Users\Public\NeoLimbus).
param(
    [string]$Root = "C:\Users\Public\NeoLimbus",
    [string]$GameDirName = "limbus",
    [string]$Config = "zig-out",
    [switch]$LuaOnly,
    [switch]$IncludeRawImages
)
$ErrorActionPreference = "Stop"
$agentDir = Split-Path -Parent $PSScriptRoot
$binDir = Join-Path $agentDir "$Config\bin"
if (-not $LuaOnly -and -not (Test-Path (Join-Path $binDir "neo-limbus-agent.exe"))) {
    throw "neo-limbus-agent.exe not found in $binDir. Run 'zig build' first."
}

New-Item -ItemType Directory -Force -Path $Root | Out-Null
$gameDir = Join-Path $Root $GameDirName
New-Item -ItemType Directory -Force -Path $gameDir | Out-Null

function Copy-Atomic([string]$Src, [string]$Dst) {
    $tmp = "$Dst.tmp"
    Copy-Item $Src $tmp -Force
    Move-Item $tmp $Dst -Force
}

if (-not $LuaOnly) {
    # 1. Binaries + required runtime DLLs (loaded from exe_dir)
    $bins = @(
        "neo-limbus-agent.exe",
        "automation_stb.dll",
        "automation_opencv_shim.dll",
        "flow_lua.dll",
        "nlc_wgc.dll",
        "limbus-automation-server.exe",
        "limbus-automation-mcp.exe"
    )
    foreach ($b in $bins) {
        $src = Join-Path $binDir $b
        if (Test-Path $src) {
            Copy-Item $src (Join-Path $Root $b) -Force
            Write-Host "copied $b"
        }
    }

    # 2. Game assets: template pack (prefer limbus_templates.bin), model (best.onnx), ocr
    $srcAssets = Join-Path $agentDir "games\limbus\assets"
    $dstAssets = Join-Path $gameDir "assets"
    New-Item -ItemType Directory -Force -Path $dstAssets | Out-Null
    $packSrc = Join-Path $srcAssets "limbus_templates.bin"
    if (Test-Path $packSrc) {
        Copy-Atomic $packSrc (Join-Path $dstAssets "limbus_templates.bin")
        Write-Host "copied limbus_templates.bin"
        if ($IncludeRawImages) {
            robocopy (Join-Path $srcAssets "images") (Join-Path $dstAssets "images") /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
            if ($LASTEXITCODE -ge 8) { throw "robocopy images failed: $LASTEXITCODE" }
        }
    } else {
        robocopy (Join-Path $srcAssets "images") (Join-Path $dstAssets "images") /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy images failed: $LASTEXITCODE" }
    }
    if (Test-Path (Join-Path $srcAssets "model")) {
        robocopy (Join-Path $srcAssets "model") (Join-Path $dstAssets "model") /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
    }
    if (Test-Path (Join-Path $srcAssets "audio")) {
        robocopy (Join-Path $srcAssets "audio") (Join-Path $dstAssets "audio") /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
    }
    $ocrSrc = Join-Path $agentDir "assets\ocr"
    robocopy $ocrSrc (Join-Path $dstAssets "ocr") /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
}

# 3. Lua shared sources (for json/cfg_defaults pre-sandbox preload) + built task dist bundles
$srcShared = Join-Path $agentDir "games\limbus\shared"
$dstShared = Join-Path $gameDir "shared"
New-Item -ItemType Directory -Force -Path $dstShared | Out-Null
foreach ($f in @("json.lua", "cfg_defaults.lua")) {
    Copy-Atomic (Join-Path $srcShared $f) (Join-Path $dstShared $f)
}

$taskSrcRoot = Join-Path $agentDir "games\limbus"
$taskCount = 0
Get-ChildItem $taskSrcRoot -Directory | ForEach-Object {
    $dist = Join-Path $_.FullName "dist"
    if (Test-Path (Join-Path $dist "$($_.Name).lua")) {
        $dd = Join-Path $gameDir $_.Name
        New-Item -ItemType Directory -Force -Path "$dd\dist" | Out-Null
        Get-ChildItem "$dist\*" -Include "*.lua", "*.json" -File | ForEach-Object {
            Copy-Atomic $_.FullName (Join-Path "$dd\dist" $_.Name)
        }
        $taskCount++
    }
}
Write-Host "deployed $taskCount task bundles to $gameDir"

if (-not $LuaOnly) {
    # 4. Update agent.cmd launch wrapper (targets LimbusCompany.exe via WGC -> PrintWindow(3))
    $cmdPath = Join-Path $Root "agent.cmd"
    $cmdContent = "@echo off`r`n`"$Root\neo-limbus-agent.exe`" --out `"$Root\agent-s7`" --process LimbusCompany.exe --game-dir `"$gameDir`"`r`n"
    [System.IO.File]::WriteAllText($cmdPath, $cmdContent, (New-Object System.Text.ASCIIEncoding))
    Write-Host "updated $cmdPath"
}
