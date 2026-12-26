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
    $catalogSrc = Join-Path $srcAssets "catalog"
    if (Test-Path $catalogSrc) {
        robocopy $catalogSrc (Join-Path $dstAssets "catalog") /MIR /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "robocopy catalog failed: $LASTEXITCODE" }
        Write-Host "copied catalog assets"
    }
}

# 2b. Preset / route / observe JSON tables (served by /api/teams/presets)
$tablesSrc = Join-Path $agentDir "games\limbus\tables"
$tablesDst = Join-Path $gameDir "tables"
if (Test-Path $tablesSrc) {
    New-Item -ItemType Directory -Force -Path $tablesDst | Out-Null
    Get-ChildItem "$tablesSrc\*" -Include "*.json", "*.tsv" -File | ForEach-Object {
        Copy-Atomic $_.FullName (Join-Path $tablesDst $_.Name)
    }
    Write-Host "deployed tables to $tablesDst"
}

# 3. Lua shared runtime preload sources + built task dist bundles (flat games/limbus/dist)
$srcSharedRuntime = Join-Path $agentDir "games\limbus\shared\runtime"
$dstSharedRuntime = Join-Path $gameDir "shared\runtime"
New-Item -ItemType Directory -Force -Path $dstSharedRuntime | Out-Null
foreach ($f in @("json.lua", "cfg_defaults.lua")) {
    Copy-Atomic (Join-Path $srcSharedRuntime $f) (Join-Path $dstSharedRuntime $f)
}

$distSrcRoot = Join-Path $agentDir "games\limbus\dist"
$distDstRoot = Join-Path $gameDir "dist"
$taskCount = 0
if (Test-Path $distSrcRoot) {
    New-Item -ItemType Directory -Force -Path $distDstRoot | Out-Null
    Get-ChildItem "$distSrcRoot\*" -Include "*.lua", "*.json" -File | ForEach-Object {
        Copy-Atomic $_.FullName (Join-Path $distDstRoot $_.Name)
        if ($_.Extension -eq ".lua") { $taskCount++ }
    }
}
Write-Host "deployed $taskCount task bundles to $distDstRoot"

if (-not $LuaOnly) {
    # 4. Update agent.cmd launch wrapper (targets LimbusCompany.exe via WGC -> PrintWindow(3))
    $cmdPath = Join-Path $Root "agent.cmd"
    $cmdContent = "@echo off`r`n`"$Root\neo-limbus-agent.exe`" --out `"$Root\agent-s7`" --process LimbusCompany.exe --game-dir `"$gameDir`"`r`n"
    [System.IO.File]::WriteAllText($cmdPath, $cmdContent, (New-Object System.Text.ASCIIEncoding))
    Write-Host "updated $cmdPath"
}
