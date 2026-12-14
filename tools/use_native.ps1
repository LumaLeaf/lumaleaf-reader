# 同时切换原生库和对应的 Dart 绑定。
#   .\tools\use_native.ps1 -Version native-v0.2.4 -Fetch
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^native-v\d+\.\d+\.\d+$')]
    [string]$Version,
    [switch]$Fetch
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$file = Join-Path $root 'native-version.txt'

$utf8 = [Text.UTF8Encoding]::new($false, $true)
$pubspec = Join-Path $root 'pubspec.yaml'
$yaml = [IO.File]::ReadAllText($pubspec, $utf8)
$refs = [regex]'(?m)(url: https://github\.com/LumaLeaf/lumaleaf-engine\.git\r?\n +ref: )\S+'
if ($refs.Matches($yaml).Count -ne 2) { throw 'Expected two LumaLeaf engine dependencies.' }

if ($Fetch) {
    & (Join-Path $PSScriptRoot 'fetch_native.ps1') -Version $Version
}
[IO.File]::WriteAllText($pubspec, $refs.Replace($yaml, '${1}' + $Version), $utf8)
[IO.File]::WriteAllText($file, $Version + "`n", $utf8)
Write-Host "Native library and Dart bindings -> $Version"
