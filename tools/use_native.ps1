# 切换产品使用的 native 版本：只改 native-version.txt，CI 与本地脚本都读它。
#   .\tools\use_native.ps1 -Version native-v0.2.1
param(
    [Parameter(Mandatory = $true)]
    [string]$Version,
    [switch]$Fetch
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$file = Join-Path $root 'native-version.txt'

$utf8 = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($file, $Version.Trim() + "`n", $utf8)
Write-Host "native-version.txt -> $Version"

if ($Fetch) {
    & (Join-Path $PSScriptRoot 'fetch_native.ps1') -Version $Version
}
