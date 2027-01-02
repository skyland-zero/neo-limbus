param(
  [string]$Version = '',
  [int]$Build = 0,
  [string]$Notes = '',
  [string]$NotesFile = '',
  [string]$Key = '',
  [string]$OutDir = '',
  [string[]]$Previous = @(),
  [string]$UiPackageDir = '',
  [string]$SevenZip = '',
  [string]$SignTool = '',
  [string[]]$SignArgs = @(),
  [switch]$SkipBuild,
  [switch]$IncludeRawImages
)

# Neo Limbus 发布打包脚本
#   pwsh -NoProfile -File dev/package_release.ps1 -Version 1.0.0 -Build 1 -Notes "更新说明"
# 产物写入 release/v<Version>/：
#   latest.json / latest.json.sig
#   pkg-<Ver>-full.nfpkg / NEO-LIMBUS-Setup-<Ver>.exe
#   可选增量包 pkg-<Ver>-delta-<PrevVer>.nfpkg（-Previous "0.1.0=release/v0.1.0/pkg-...-full.nfpkg"）
#   files-<Ver>.json / report-<Ver>.json

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$utf8 = [System.Text.UTF8Encoding]::new($false)

function Write-Utf8([string]$path, [string]$text) {
  $parent = Split-Path -Parent $path
  if ($parent -and -not (Test-Path $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
  [System.IO.File]::WriteAllText($path, $text, $utf8)
}

function Get-Sha256Hex([string]$path) {
  return (Get-FileHash -Path $path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Invoke-Robocopy([string]$src, [string]$dst, [string[]]$argsExtra = @()) {
  if (-not (Test-Path $src)) { throw "missing source directory: $src" }
  New-Item -ItemType Directory -Force -Path $dst | Out-Null
  $roboArgs = @($src, $dst, '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:1', '/W:1') + $argsExtra
  & robocopy @roboArgs | Out-Null
  if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE): $src -> $dst" }
}

if (-not $SevenZip) {
  $default7z = 'C:\Program Files\7-Zip\7z.exe'
  if (Test-Path $default7z) {
    $SevenZip = $default7z
  } else {
    $cmd7z = Get-Command 7z -ErrorAction SilentlyContinue
    if ($cmd7z) { $SevenZip = $cmd7z.Source } else { throw '未找到 7z.exe，请安装 7-Zip 或通过 -SevenZip 指定路径' }
  }
}

if (-not $Key) { $Key = Join-Path $root 'keys\update.secret' }
if (-not (Test-Path $Key)) { throw "signing key not found: $Key (run zig-out\\bin\\automation-release-tool.exe keygen keys)" }
$Key = (Resolve-Path $Key).Path

$nshCfg = Get-Content (Join-Path $root 'ui\nsh.json') -Raw | ConvertFrom-Json
if (-not $Version) { $Version = [string]$nshCfg.version }
if ($Build -le 0) { $Build = [int]$nshCfg.build }
if ($Version -notmatch '^\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?$') { throw "invalid version: $Version" }
if ($Build -le 0) { throw "invalid build number: $Build" }

if ($NotesFile) {
  if (-not (Test-Path $NotesFile)) { throw "notes file not found: $NotesFile" }
  $Notes = Get-Content $NotesFile -Raw
}
if (-not $Notes) { $Notes = "Neo Limbus v$Version`n- 常规更新" }
$Notes = $Notes.TrimEnd()

if (-not $OutDir) { $OutDir = Join-Path $root 'release' }
if (-not [System.IO.Path]::IsPathRooted($OutDir)) { $OutDir = Join-Path $root $OutDir }
$verOut = Join-Path $OutDir ("v" + $Version)
New-Item -ItemType Directory -Force -Path $verOut | Out-Null

$work = Join-Path $env:TEMP ("neo-limbus-release-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $work | Out-Null
try {
  if (-not $SkipBuild) {
    Write-Host "[release] building ReleaseFast (stripped) artifacts..."
    $zigOut = Join-Path $work 'zigout'
    & zig build --prefix $zigOut -Doptimize=ReleaseFast -Dstrip=true -Ddebug-logs=false install release-tool updater-tool installer-tool launcher-tool
    if ($LASTEXITCODE -ne 0) { throw 'zig build failed' }
    $binDir = Join-Path $zigOut 'bin'
  } else {
    $binDir = Join-Path $root 'zig-out\bin'
  }
  $tool = Join-Path $binDir 'automation-release-tool.exe'
  $stub = Join-Path $binDir 'automation-installer.exe'

  $requiredBins = @(
    'limbus-automation-server.exe',
    'neo-limbus-agent.exe',
    'neo-limbus-viewer.exe',
    'automation-updater.exe',
    'automation-installer.exe',
    'automation-release-tool.exe',
    'automation-launcher.exe',
    'automation_stb.dll',
    'flow_lua.dll',
    'automation_opencv_shim.dll'
  )
  foreach ($name in $requiredBins) {
    $p = Join-Path $binDir $name
    if (-not (Test-Path $p)) { throw "missing build artifact: $p" }
  }

  # 1. NSH UI package
  $uiPkg = $UiPackageDir
  if ($uiPkg) {
    $uiPkg = (Resolve-Path $uiPkg).Path
  } else {
    $nshOut = Join-Path $work 'nshpkg'
    Push-Location (Join-Path $root 'ui')
    try {
      $iconPath = Join-Path $root 'assets\branding\app_icon_1024.png'
      Write-Host "[release] nsh package (windows) v$Version build $Build..."
      if (Test-Path $iconPath) {
        & nsh package --target windows -o $nshOut --app-version $Version --build $Build --icon $iconPath
      } else {
        & nsh package --target windows -o $nshOut --app-version $Version --build $Build
      }
      if ($LASTEXITCODE -ne 0) { throw 'nsh package failed' }
    } finally { Pop-Location }
    $pkgCandidates = @(Get-ChildItem $nshOut -Directory | Select-Object -First 1)
    if ($pkgCandidates.Count -eq 0) { throw "nsh package produced no output directory under $nshOut" }
    $uiPkg = $pkgCandidates[0].FullName
  }
  $uiExeItem = Get-ChildItem $uiPkg -File -Filter '*.exe' | Select-Object -First 1
  if (-not $uiExeItem) { throw "missing packaged UI exe in $uiPkg" }
  $uiExe = $uiExeItem.FullName
  if (-not (Test-Path (Join-Path $uiPkg 'nsh\bundle.nshc'))) { throw "missing nsh bundle in $uiPkg" }

  # 2. Stage install tree (same layout as installed app)
  $stage = Join-Path $work 'stage'
  New-Item -ItemType Directory -Force -Path $stage, (Join-Path $stage 'bin') | Out-Null

  Copy-Item -Force $uiExe (Join-Path $stage 'Neo Limbus UI.exe')
  Copy-Item -Recurse -Force (Join-Path $uiPkg 'nsh') (Join-Path $stage 'nsh')
  Copy-Item -Force (Join-Path $binDir 'automation-launcher.exe') (Join-Path $stage 'Neo Limbus.exe')

  # 安装版由启动器拉起后端；capabilities.json 只保留可执行名，去掉开发机上的绝对路径。
  $capPath = Join-Path $stage 'nsh\capabilities.json'
  if (Test-Path $capPath) {
    $cap = Get-Content $capPath -Raw | ConvertFrom-Json
    if ($cap.process -and $cap.process.execute) {
      $cap.process.execute = @($cap.process.execute | Where-Object { $_ -notmatch '[\\/]' })
      Write-Utf8 $capPath (($cap | ConvertTo-Json -Depth 12 -Compress) + "`n")
    }
  }

  $shipBins = @(
    'limbus-automation-server.exe',
    'neo-limbus-agent.exe',
    'neo-limbus-viewer.exe',
    'automation-updater.exe',
    'automation_stb.dll',
    'flow_lua.dll',
    'automation_opencv_shim.dll'
  )
  foreach ($name in $shipBins) {
    Copy-Item -Force (Join-Path $binDir $name) (Join-Path $stage 'bin' $name)
  }
  $wgcDll = Join-Path $binDir 'nlc_wgc.dll'
  if (Test-Path $wgcDll) {
    Copy-Item -Force $wgcDll (Join-Path $stage 'bin\nlc_wgc.dll')
  }

  $verJson = ([ordered]@{ version = $Version; build = $Build } | ConvertTo-Json -Compress) + "`n"
  Write-Utf8 (Join-Path $stage 'version.json') $verJson

  if (Test-Path (Join-Path $root 'LICENSE')) {
    Copy-Item -Force (Join-Path $root 'LICENSE') (Join-Path $stage 'LICENSE')
  }
  if (Test-Path (Join-Path $root 'THIRD_PARTY_NOTICES.md')) {
    Copy-Item -Force (Join-Path $root 'THIRD_PARTY_NOTICES.md') (Join-Path $stage 'THIRD_PARTY_NOTICES.md')
  }
  if (Test-Path (Join-Path $root 'README.md')) {
    Copy-Item -Force (Join-Path $root 'README.md') (Join-Path $stage 'README.md')
  }
  Write-Utf8 (Join-Path $stage 'README.txt') @"
Neo Limbus v$Version (Windows x64)
==================================

启动方式
- 双击 Neo Limbus.exe（或开始菜单快捷方式），启动器会自动拉起内置后端并打开界面。
- 运行时配置/日志默认保存在本目录（安装根目录）；卸载默认保留用户数据。

目录说明
- Neo Limbus.exe         启动器（拉起 bin/limbus-automation-server.exe 与界面）
- Neo Limbus UI.exe      NSH 界面
- nsh/                   界面运行时 bundle 与资源
- bin/                   后端服务、子会话 agent/viewer、更新助手与运行期 DLL
- assets/ocr/            PP-OCRv4 模型与 ONNX Runtime
- games/limbus/          游戏包（Lua 任务产物/模板包/模型/音频）

应用内更新
- 在 设置 → 更新与源配置 中检查并安装新版本；下载支持断点续传并校验签名。
- 卸载可在 Windows 设置的应用列表或运行 bin\automation-updater.exe --uninstall。
"@

  if (Test-Path (Join-Path $root 'assets\ocr')) {
    Invoke-Robocopy (Join-Path $root 'assets\ocr') (Join-Path $stage 'assets\ocr')
  }

  $gameSrc = Join-Path $root 'games\limbus'
  $gameDst = Join-Path $stage 'games\limbus'
  New-Item -ItemType Directory -Force -Path $gameDst | Out-Null
  Copy-Item -Force (Join-Path $gameSrc 'game.json') (Join-Path $gameDst 'game.json')

  $buildLuaExe = Join-Path $binDir 'automation-build-lua.exe'
  $distDst = Join-Path $gameDst 'dist'
  if (Test-Path $buildLuaExe) {
    Write-Host "[release] building stripped Lua bundles (--strip-debug)..."
    & $buildLuaExe --game-root $gameSrc --dist-dir $distDst all --strip-debug
    if ($LASTEXITCODE -ne 0) { throw 'automation-build-lua --strip-debug failed' }
  } else {
    $distSrc = Join-Path $gameSrc 'dist'
    if (-not (Test-Path $distSrc) -or @(Get-ChildItem $distSrc -Filter '*.lua' -File).Count -eq 0) {
      throw "games/limbus/dist 缺少 Lua 构建产物，发布前需先运行 zig build build-lua"
    }
    Invoke-Robocopy $distSrc $distDst
  }

  $sharedRuntimeSrc = Join-Path $gameSrc 'shared\runtime'
  if (Test-Path $sharedRuntimeSrc) {
    Invoke-Robocopy $sharedRuntimeSrc (Join-Path $gameDst 'shared\runtime')
  }

  $srcAssets = Join-Path $gameSrc 'assets'
  $dstAssets = Join-Path $gameDst 'assets'
  New-Item -ItemType Directory -Force -Path $dstAssets | Out-Null
  $packSrc = Join-Path $srcAssets 'limbus_templates.bin'
  if (Test-Path $packSrc) {
    Copy-Item -Force $packSrc (Join-Path $dstAssets 'limbus_templates.bin')
    if ($IncludeRawImages -and (Test-Path (Join-Path $srcAssets 'images'))) {
      Invoke-Robocopy (Join-Path $srcAssets 'images') (Join-Path $dstAssets 'images')
    }
  } elseif (Test-Path (Join-Path $srcAssets 'images')) {
    Invoke-Robocopy (Join-Path $srcAssets 'images') (Join-Path $dstAssets 'images')
  }
  foreach ($extra in @('model', 'audio')) {
    $ep = Join-Path $srcAssets $extra
    if (Test-Path $ep) { Invoke-Robocopy $ep (Join-Path $dstAssets $extra) }
  }
  $themeYaml = Join-Path $srcAssets 'theme_pack_list.yaml'
  if (Test-Path $themeYaml) { Copy-Item -Force $themeYaml (Join-Path $dstAssets 'theme_pack_list.yaml') }
  $catalogPackSrc = Join-Path $srcAssets 'limbus_catalog.bin'
  $catalogSrc = Join-Path $srcAssets 'catalog'
  if (Test-Path $catalogPackSrc) {
    Copy-Item -Force $catalogPackSrc (Join-Path $dstAssets 'limbus_catalog.bin')
  } elseif (Test-Path $catalogSrc) {
    Invoke-Robocopy $catalogSrc (Join-Path $dstAssets 'catalog') @('/XD', '_meta')
  }
  foreach ($packName in @('limbus_gifts.bin', 'limbus_portraits.bin')) {
    $packFile = Join-Path $srcAssets $packName
    if (Test-Path $packFile) {
      Copy-Item -Force $packFile (Join-Path $dstAssets $packName)
    }
  }

  # 3. File manifest + hash cache of staged tree
  Write-Host "[release] hashing staged files..."
  $stageFiles = @(Get-ChildItem $stage -Recurse -File | Sort-Object FullName)
  $stageRoot = (Get-Item -LiteralPath $stage).FullName.TrimEnd('\', '/')
  $fileEntries = New-Object System.Collections.Generic.List[object]
  $currentHashes = @{}
  [long]$rawBytes = 0
  foreach ($f in $stageFiles) {
    $rel = [System.IO.Path]::GetRelativePath($stageRoot, $f.FullName).Replace('\', '/')
    $hash = Get-Sha256Hex $f.FullName
    $currentHashes[$rel] = $hash
    $rawBytes += $f.Length
    $fileEntries.Add([ordered]@{ path = $rel; size = $f.Length; sha256 = $hash })
  }
  Write-Utf8 (Join-Path $verOut "files-$Version.json") (($fileEntries | ConvertTo-Json -Depth 5) + "`n")
  Write-Host ("[release] staged {0} files, {1:N1} MB raw" -f $stageFiles.Count, ($rawBytes / 1MB))

  # 4. Full package + installer
  $pkgName = "pkg-$Version-full.nfpkg"
  $pkgPath = Join-Path $verOut $pkgName
  & $tool pack $stage $pkgPath --sevenzip $SevenZip
  if ($LASTEXITCODE -ne 0) { throw 'release_tool pack (full) failed' }
  $fullHash = Get-Sha256Hex $pkgPath
  $fullSize = (Get-Item $pkgPath).Length

  $setupName = "NEO-LIMBUS-Setup-$Version.exe"
  $setupPath = Join-Path $verOut $setupName
  & $tool make-installer $stub $pkgPath $setupPath --key $Key
  if ($LASTEXITCODE -ne 0) { throw 'release_tool make-installer failed' }
  if ($SignTool) {
    Write-Host "[release] Authenticode signing $setupName..."
    & $SignTool @SignArgs $setupPath
    if ($LASTEXITCODE -ne 0) { throw 'Authenticode signing failed' }
  }

  # 5. Deltas (NFPKG01 file-level) + binary patches (NFPCH01 Gear-CDC) from previous full packages
  $deltasManifest = [ordered]@{}
  $patchesManifest = [ordered]@{}
  $deltaReports = New-Object System.Collections.Generic.List[object]
  foreach ($spec in $Previous) {
    $eq = $spec.IndexOf('=')
    if ($eq -le 0) { throw "invalid -Previous '$spec' (expected <version>=<path-to-full.nfpkg>)" }
    $prevVer = $spec.Substring(0, $eq).Trim()
    $prevPath = $spec.Substring($eq + 1).Trim()
    if (-not [System.IO.Path]::IsPathRooted($prevPath)) { $prevPath = Join-Path $root $prevPath }
    if (-not (Test-Path $prevPath)) { throw "previous package not found: $prevPath" }
    $prevDir = Join-Path $work ("prev-" + $prevVer)
    & $tool unpack $prevPath $prevDir
    if ($LASTEXITCODE -ne 0) { throw "unpack previous package failed: $prevPath" }
    $prevRoot = (Get-Item -LiteralPath $prevDir).FullName.TrimEnd('\', '/')
    $prevHashes = @{}
    foreach ($pf in @(Get-ChildItem $prevDir -Recurse -File)) {
      $rel = [System.IO.Path]::GetRelativePath($prevRoot, $pf.FullName).Replace('\', '/')
      $prevHashes[$rel] = Get-Sha256Hex $pf.FullName
    }

    # 5a. File-level delta (backward compatible with v1 clients)
    $deltaStage = Join-Path $work ("delta-" + $prevVer)
    New-Item -ItemType Directory -Force -Path $deltaStage | Out-Null
    [int]$changed = 0
    [int]$removed = 0
    foreach ($rel in ($currentHashes.Keys | Sort-Object)) {
      if ($prevHashes.ContainsKey($rel) -and $prevHashes[$rel] -eq $currentHashes[$rel]) { continue }
      $src = Join-Path $stage ($rel.Replace('/', '\'))
      $dst = Join-Path $deltaStage ($rel.Replace('/', '\'))
      $parent = Split-Path -Parent $dst
      if ($parent -and -not (Test-Path $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
      Copy-Item -Force $src $dst
      $changed++
    }
    $removedLines = New-Object System.Collections.Generic.List[string]
    foreach ($rel in ($prevHashes.Keys | Sort-Object)) {
      if (-not $currentHashes.ContainsKey($rel)) { $removedLines.Add($rel); $removed++ }
    }
    if ($removedLines.Count -gt 0) {
      Write-Utf8 (Join-Path $deltaStage 'remove.txt') (($removedLines -join "`n") + "`n")
    }
    $deltaName = "pkg-$Version-delta-$prevVer.nfpkg"
    $deltaPath = Join-Path $verOut $deltaName
    & $tool pack $deltaStage $deltaPath --sevenzip $SevenZip
    if ($LASTEXITCODE -ne 0) { throw "release_tool pack (delta $prevVer) failed" }
    $deltaHash = Get-Sha256Hex $deltaPath
    $deltaSize = (Get-Item $deltaPath).Length
    $keepDelta = ($deltaSize * 100) -lt ($fullSize * 85)
    if ($keepDelta) {
      $deltasManifest[$prevVer] = [ordered]@{ url = $deltaName; size = $deltaSize; sha256 = $deltaHash }
    } else {
      Remove-Item -Force $deltaPath -ErrorAction SilentlyContinue
      Write-Host ("[release] skipped oversized delta {0} -> {1}: {2:N2} MB vs full {3:N2} MB" -f $prevVer, $Version, ($deltaSize / 1MB), ($fullSize / 1MB))
    }

    # 5b. Binary Gear-CDC patch (NFPCH01) + mandatory roundtrip SHA-256 verification
    $patchName = "pkg-$Version-patch-$prevVer.nfpch"
    $patchPath = Join-Path $verOut $patchName
    $patchVerify = Join-Path $work ("patch-verify-" + $prevVer)
    $patchSize = 0
    $patchHash = ''
    $keepPatch = $false
    & $tool make-patch $prevDir $stage $patchPath --sevenzip $SevenZip
    if ($LASTEXITCODE -ne 0) { throw "release_tool make-patch ($prevVer) failed" }
    $patchSize = (Get-Item $patchPath).Length
    $compareRef = if ($keepDelta) { $deltaSize * 90 } else { $fullSize * 85 }
    if (($patchSize * 100) -lt $compareRef -and ($patchSize * 100) -lt ($fullSize * 85)) {
      & $tool apply-patch $patchPath $prevDir $patchVerify
      if ($LASTEXITCODE -ne 0) { throw "patch roundtrip verification failed ($prevVer -> $Version)" }
      $rebuilt = @{}
      foreach ($pKey in $prevHashes.Keys) { $rebuilt[$pKey] = $prevHashes[$pKey] }
      $verifyRoot = (Get-Item -LiteralPath $patchVerify).FullName.TrimEnd('\', '/')
      foreach ($vf in @(Get-ChildItem $patchVerify -Recurse -File)) {
        $vrel = [System.IO.Path]::GetRelativePath($verifyRoot, $vf.FullName).Replace('\', '/')
        if ($vrel -eq 'remove.txt') {
          foreach ($rline in (Get-Content $vf.FullName)) {
            $rt = $rline.Trim()
            if ($rt) { [void]$rebuilt.Remove($rt) }
          }
          continue
        }
        $vhash = Get-Sha256Hex $vf.FullName
        if (-not $currentHashes.ContainsKey($vrel) -or $currentHashes[$vrel] -ne $vhash) {
          throw "patch verify mismatch for '$vrel' ($prevVer -> $Version)"
        }
        $rebuilt[$vrel] = $vhash
      }
      if ($rebuilt.Count -ne $currentHashes.Count) {
        throw "patch verify file count mismatch: rebuilt=$($rebuilt.Count) expected=$($currentHashes.Count)"
      }
      foreach ($ck in $currentHashes.Keys) {
        if (-not $rebuilt.ContainsKey($ck) -or $rebuilt[$ck] -ne $currentHashes[$ck]) {
          throw "patch verify final hash mismatch for '$ck' ($prevVer -> $Version)"
        }
      }
      $patchHash = Get-Sha256Hex $patchPath
      $patchesManifest[$prevVer] = [ordered]@{ url = $patchName; size = $patchSize; sha256 = $patchHash }
      $keepPatch = $true
      Write-Host ("[release] patch {0} -> {1}: {2:N2} MB (verified, {3:N1}% of full)" -f $prevVer, $Version, ($patchSize / 1MB), (($patchSize * 100.0) / $fullSize))
    } else {
      Remove-Item -Force $patchPath -ErrorAction SilentlyContinue
      Write-Host ("[release] skipped patch {0} -> {1}: {2:N2} MB (not meaningfully smaller)" -f $prevVer, $Version, ($patchSize / 1MB))
    }

    $deltaReports.Add([ordered]@{
      from = $prevVer
      delta_file = if ($keepDelta) { $deltaName } else { $null }
      delta_size = if ($keepDelta) { $deltaSize } else { 0 }
      delta_sha256 = if ($keepDelta) { $deltaHash } else { $null }
      patch_file = if ($keepPatch) { $patchName } else { $null }
      patch_size = if ($keepPatch) { $patchSize } else { 0 }
      patch_sha256 = if ($keepPatch) { $patchHash } else { $null }
      changed_or_new_files = $changed
      removed_files = $removed
    })
    Write-Host ("[release] delta {0} -> {1}: {2} changed, {3} removed, delta={4:N2} MB (kept={5})" -f $prevVer, $Version, $changed, $removed, ($deltaSize / 1MB), $keepDelta)
    Remove-Item -Recurse -Force $prevDir, $deltaStage, $patchVerify -ErrorAction SilentlyContinue
  }

  # 6. Signed manifest
  $manifest = [ordered]@{
    version = $Version
    build = $Build
    notes = [ordered]@{ 'zh-CN' = $Notes }
    full = [ordered]@{ url = $pkgName; size = $fullSize; sha256 = $fullHash }
  }
  if ($deltasManifest.Count -gt 0) { $manifest['deltas'] = $deltasManifest }
  if ($patchesManifest.Count -gt 0) { $manifest['patches'] = $patchesManifest }
  $manifestPath = Join-Path $verOut 'latest.json'
  Write-Utf8 $manifestPath (($manifest | ConvertTo-Json -Depth 8 -Compress) + "`n")
  $sigPath = Join-Path $verOut 'latest.json.sig'
  & $tool sign $manifestPath $Key $sigPath
  if ($LASTEXITCODE -ne 0) { throw 'release_tool sign failed' }

  $setupSize = (Get-Item $setupPath).Length
  $report = [ordered]@{
    version = $Version
    build = $Build
    generated_at = (Get-Date).ToString('o')
    files = $stageFiles.Count
    raw_bytes = $rawBytes
    full = [ordered]@{ file = $pkgName; size = $fullSize; sha256 = $fullHash }
    installer = [ordered]@{ file = $setupName; size = $setupSize; sha256 = (Get-Sha256Hex $setupPath) }
    deltas = $deltaReports
  }
  Write-Utf8 (Join-Path $verOut "report-$Version.json") (($report | ConvertTo-Json -Depth 8) + "`n")

  Write-Host ''
  Write-Host "[release] done: $verOut"
  Write-Host "  latest.json + latest.json.sig"
  Write-Host ("  {0}  {1:N1} MB" -f $pkgName, ($fullSize / 1MB))
  Write-Host ("  {0}  {1:N1} MB" -f $setupName, ($setupSize / 1MB))
  foreach ($d in $deltaReports) {
    if ($d.delta_file) { Write-Host ("  {0}  {1:N2} MB (delta from {2})" -f $d.delta_file, ($d.delta_size / 1MB), $d.from) }
    if ($d.patch_file) { Write-Host ("  {0}  {1:N2} MB (patch from {2})" -f $d.patch_file, ($d.patch_size / 1MB), $d.from) }
  }
  Write-Host "  files-$Version.json / report-$Version.json"
  Write-Host 'Upload latest.json, latest.json.sig, full/delta/patch packages and the setup exe to the GitHub Release.'
} finally {
  if (Test-Path $work) { Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue }
}
