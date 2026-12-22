$ErrorActionPreference = "Stop"

$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$BuildDir = Join-Path $Root "build"
$DistDir = Join-Path $Root "dist\PureMusic"

$GeneratorArgs = @()
if (Get-Command ninja -ErrorAction SilentlyContinue) {
  $GeneratorArgs = @("-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release")
}

cmake -S $Root -B $BuildDir @GeneratorArgs
cmake --build $BuildDir --config Release --parallel

New-Item -ItemType Directory -Force -Path $DistDir | Out-Null

$CoreExe = Join-Path $BuildDir "Release\PureMusic.exe"
if (-not (Test-Path $CoreExe)) {
  $CoreExe = Join-Path $BuildDir "PureMusic.exe"
}
Copy-Item $CoreExe -Destination (Join-Path $DistDir "PureMusic.exe") -Force

$UiExe = Join-Path $BuildDir "Release\PureMusicUI.exe"
if (-not (Test-Path $UiExe)) {
  $UiExe = Join-Path $BuildDir "PureMusicUI.exe"
}
if (Test-Path $UiExe) {
  Copy-Item $UiExe -Destination (Join-Path $DistDir "PureMusicUI.exe") -Force
}

Write-Host "Built: $DistDir"
Get-ChildItem $DistDir | Select-Object Name, @{Name="SizeKB";Expression={[math]::Round($_.Length / 1KB, 1)}}
