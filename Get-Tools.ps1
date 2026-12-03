#Requires -Version 5.1
# TheKit - Optional Portable Tools Downloader (Android platform-tools: adb & fastboot)
# Copyright (C) 2026 Cabrel (github.com/cabreltech/TheKit)
# Licensed under the GNU General Public License v3.0

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$binDir = Join-Path $root 'Bin'
New-Item -ItemType Directory -Path $binDir -Force | Out-Null

$zipPath = Join-Path $env:TEMP 'platform-tools-latest-windows.zip'
$url = 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip'

Write-Host "Downloading official Google Android platform-tools (adb & fastboot)..." -ForegroundColor Cyan
Invoke-WebRequest -Uri $url -OutFile $zipPath -UseBasicParsing

Write-Host "Extracting to $binDir\platform-tools ..." -ForegroundColor Cyan
if (Test-Path "$binDir\platform-tools") {
    Remove-Item "$binDir\platform-tools" -Recurse -Force
}
Expand-Archive -Path $zipPath -DestinationPath $binDir -Force
Remove-Item $zipPath -Force -ErrorAction SilentlyContinue

Write-Host "Done! adb and fastboot are ready in $binDir\platform-tools" -ForegroundColor Green
