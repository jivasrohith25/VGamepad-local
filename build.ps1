<#
  Builds both native apps and collects them in .\dist

    dist\VController.apk                  -> install on Android phones
    dist\VController-Host\VController.exe -> run on the Windows PC (keep the folder together)

  Usage:  powershell -ExecutionPolicy Bypass -File .\build.ps1 [-SkipApk] [-SkipExe] [-Test]
#>
param([switch]$SkipApk, [switch]$SkipExe, [switch]$Test)
$ErrorActionPreference = 'Stop'

$root = $PSScriptRoot
$app = Join-Path $root 'app'
$dist = Join-Path $root 'dist'

$flutter = (Get-Command flutter -ErrorAction SilentlyContinue).Source
if (-not $flutter) { $flutter = Join-Path $env:USERPROFILE 'flutter\bin\flutter.bat' }
if (-not (Test-Path $flutter)) { throw 'Flutter SDK not found. Install Flutter and add it to PATH.' }

# Gradle 9 needs JDK 17+. Prefer a modern JDK for this build only.
$jdk = Get-ChildItem 'C:\Program Files\Eclipse Adoptium', 'C:\Program Files\Java', 'C:\Program Files\Microsoft' -Directory -ErrorAction SilentlyContinue |
  Where-Object { $_.Name -match 'jdk-(\d+)' -and [int]$Matches[1] -ge 17 } |
  Sort-Object { [int]($_.Name -replace '^jdk-(\d+).*', '$1') } -Descending | Select-Object -First 1
if ($jdk) { $env:JAVA_HOME = $jdk.FullName; Write-Host "Using JDK: $($jdk.FullName)" }

New-Item -ItemType Directory -Force $dist | Out-Null
Push-Location $app
try {
  & $flutter pub get
  if ($Test) { & $flutter test; if ($LASTEXITCODE) { throw 'Tests failed' } }

  if (-not $SkipExe) {
    & $flutter build windows --release
    if ($LASTEXITCODE) { throw 'Windows build failed' }
    $hostOut = Join-Path $dist 'VController-Host'
    if (Test-Path $hostOut) { Remove-Item -Recurse -Force $hostOut }
    Copy-Item -Recurse (Join-Path $app 'build\windows\x64\runner\Release') $hostOut
    Write-Host "Host: $hostOut\VController.exe"
  }

  if (-not $SkipApk) {
    & $flutter build apk --release
    if ($LASTEXITCODE) { throw 'APK build failed' }
    Copy-Item -Force (Join-Path $app 'build\app\outputs\flutter-apk\app-release.apk') (Join-Path $dist 'VController.apk')
    Write-Host "Phone: $dist\VController.apk"
  }
} finally {
  Pop-Location
}
