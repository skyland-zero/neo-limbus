param(
  [string]$AndroidJar = '',
  [string]$Kotlinc = '',
  [string]$R8Jar = '',
  [string]$JavaHome = '',
  [switch]$Clean
)

# 构建 Android 端 Kotlin app_process helper，输出
# framework/device/android_helper/prebuilt/neo_automation_adb_helper.dex
#
# 依赖 Android Studio 自带的 kotlinc / JBR / r8；android.jar 优先从 SDK 读取，
# 否则下载 API 28 stub 到 %LOCALAPPDATA%\neo-limbus-build（仅开发者首次需要联网）。
# 发布包只带 prebuilt dex，不需要运行本脚本。

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$helperRoot = Join-Path $root 'framework\device\android_helper'
$srcDir = Join-Path $helperRoot 'src\main\kotlin'
$buildDir = Join-Path $helperRoot 'build'
$prebuiltDir = Join-Path $helperRoot 'prebuilt'
$prebuiltDex = Join-Path $prebuiltDir 'neo_automation_adb_helper.dex'
$rules = Join-Path $helperRoot 'r8-rules.pro'

function Resolve-AndroidStudio {
  $candidates = @(
    $env:ANDROID_STUDIO,
    'C:\Program Files\Android\Android Studio',
    (Join-Path $env:LOCALAPPDATA 'Programs\Android Studio')
  ) | Where-Object { $_ -and (Test-Path $_) }
  foreach ($candidate in $candidates) {
    if (Test-Path (Join-Path $candidate 'plugins\Kotlin\kotlinc\bin\kotlinc.bat')) {
      return (Resolve-Path $candidate).Path
    }
  }
  return ''
}

$studio = Resolve-AndroidStudio
if (-not $studio -and (-not $Kotlinc -or -not $R8Jar)) {
  throw '未找到 Android Studio；请通过 -Kotlinc / -R8Jar 指定工具路径。'
}
if (-not $Kotlinc) { $Kotlinc = Join-Path $studio 'plugins\Kotlin\kotlinc\bin\kotlinc.bat' }
if (-not $JavaHome) {
  $JavaHome = if ($studio -and (Test-Path (Join-Path $studio 'jbr\bin\java.exe'))) {
    (Join-Path $studio 'jbr')
  } else {
    $env:JAVA_HOME
  }
}
if (-not $JavaHome -or -not (Test-Path (Join-Path $JavaHome 'bin\java.exe'))) {
  throw '未找到 Java；请通过 -JavaHome 指定 JDK/JBR。'
}
$javaExe = Join-Path $JavaHome 'bin\java.exe'
if (-not $R8Jar) { $R8Jar = Join-Path $studio 'plugins\android\lib\r8.jar' }
if (-not (Test-Path $R8Jar)) {
  throw "r8.jar 不存在: $R8Jar"
}
if (-not (Test-Path $Kotlinc)) {
  throw "kotlinc 不存在: $Kotlinc"
}
$stdlib = Join-Path (Split-Path -Parent (Split-Path -Parent $Kotlinc)) 'lib\kotlin-stdlib.jar'
if (-not (Test-Path $stdlib)) {
  throw "kotlin-stdlib.jar 不存在: $stdlib"
}
if (-not (Test-Path $rules)) {
  throw "R8 规则不存在: $rules"
}

function Resolve-AndroidJar {
  $sdkRoots = @($env:ANDROID_HOME, $env:ANDROID_SDK_ROOT, (Join-Path $env:LOCALAPPDATA 'Android\Sdk')) |
    Where-Object { $_ -and (Test-Path $_) }
  foreach ($sdk in $sdkRoots) {
    $platforms = Join-Path $sdk 'platforms'
    if (-not (Test-Path $platforms)) { continue }
    $androidDirs = Get-ChildItem -Path $platforms -Directory -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -match '^android-\d+$' } |
      Sort-Object { [int]($_.Name -replace '^android-', '') } -Descending
    foreach ($dir in $androidDirs) {
      $candidate = Join-Path $dir.FullName 'android.jar'
      if (Test-Path $candidate) { return $candidate }
    }
  }
  $cacheDir = Join-Path $env:LOCALAPPDATA 'neo-limbus-build'
  New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
  $cacheJar = Join-Path $cacheDir 'android-28.jar'
  if (-not (Test-Path $cacheJar)) {
    Write-Host "下载 android-28.jar -> $cacheJar"
    Invoke-WebRequest -Uri 'https://raw.githubusercontent.com/Sable/android-platforms/master/android-28/android.jar' `
      -OutFile $cacheJar -UseBasicParsing
  }
  return $cacheJar
}

if (-not $AndroidJar) { $AndroidJar = Resolve-AndroidJar }
if (-not (Test-Path $AndroidJar)) {
  throw "android.jar 不存在: $AndroidJar"
}

if ($Clean -and (Test-Path $buildDir)) {
  Remove-Item -Recurse -Force $buildDir
}
New-Item -ItemType Directory -Force -Path $buildDir | Out-Null
New-Item -ItemType Directory -Force -Path $prebuiltDir | Out-Null

$sources = Get-ChildItem -Path $srcDir -Recurse -Filter *.kt | ForEach-Object { $_.FullName }
if ($sources.Count -eq 0) { throw "Kotlin 源文件为空: $srcDir" }

$helperJar = Join-Path $buildDir 'helper.jar'
if (Test-Path $helperJar) { Remove-Item -Force $helperJar }
$env:JAVA_HOME = $JavaHome
Write-Host "kotlinc: $Kotlinc"
& $Kotlinc -jvm-target 1.8 -classpath $AndroidJar -d $helperJar $sources
if ($LASTEXITCODE -ne 0) { throw "kotlinc 失败 ($LASTEXITCODE)" }

$dexDir = Join-Path $buildDir 'dex'
if (Test-Path $dexDir) { Remove-Item -Recurse -Force $dexDir }
New-Item -ItemType Directory -Force -Path $dexDir | Out-Null
Write-Host "R8: $R8Jar"
& $javaExe -cp $R8Jar com.android.tools.r8.R8 --release --min-api 26 `
  --lib $AndroidJar --pg-conf $rules --output $dexDir $helperJar $stdlib
if ($LASTEXITCODE -ne 0) { throw "R8 失败 ($LASTEXITCODE)" }

$dexs = Get-ChildItem -Path $dexDir -Filter 'classes*.dex' | Sort-Object Name
if ($dexs.Count -ne 1 -or $dexs[0].Name -ne 'classes.dex') {
  throw "期望单个 classes.dex，实际得到: $($dexs.Name -join ', ')"
}
Copy-Item $dexs[0].FullName $prebuiltDex -Force
$hash = (Get-FileHash -Path $prebuiltDex -Algorithm SHA256).Hash.ToLowerInvariant()
$size = (Get-Item $prebuiltDex).Length
Write-Host "已生成 $prebuiltDex ($size bytes, sha256=$hash)"
