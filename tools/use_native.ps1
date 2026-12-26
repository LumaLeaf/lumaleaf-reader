# Switch the native library and its Dart binding at the same time.
#   .\tools\use_native.ps1 -Version native-v0.2.8 -Fetch
# Only the Quirewise ref in pubspec.yaml and native-version.txt are changed.
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^native-v0\.2\.(0|[1-9][0-9]*)$')]
    [string]$Version,
    [switch]$Fetch
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$file = Join-Path $root 'native-version.txt'

$utf8 = [Text.UTF8Encoding]::new($false, $true)
$pubspec = Join-Path $root 'pubspec.yaml'
$yaml = [IO.File]::ReadAllText($pubspec, $utf8)
$refs = [regex]'(?m)(url: https://github\.com/Quirewise/quirewise-pdf-sdk\.git\r?\n +ref: )\S+(\r?\n +path: bindings/dart\r?$)'
if ($refs.Matches($yaml).Count -ne 1) {
    throw 'Expected one Quirewise PDF dependency pinned to bindings/dart.'
}

if ($Fetch) {
    & (Join-Path $PSScriptRoot 'fetch_native.ps1') -Version $Version
}
[IO.File]::WriteAllText($pubspec, $refs.Replace($yaml, '${1}' + $Version + '${2}'), $utf8)
[IO.File]::WriteAllText($file, $Version + "`n", $utf8)
$updated = [IO.File]::ReadAllText($pubspec, $utf8)
$pinned = [regex]::Matches($updated, '(?m)^ +ref: (native-v0\.2\.\S+)\r?$')
if ($pinned.Count -ne 1 -or $pinned[0].Groups[1].Value -cne $Version) {
    throw 'The Quirewise PDF dependency was not updated exactly once.'
}
Write-Host "Native library and Dart bindings -> $Version"
