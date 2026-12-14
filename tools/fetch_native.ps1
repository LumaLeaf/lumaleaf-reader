# 拉取 CI 构建的 native 库到 third_party/quirewise。
# 版本来自仓库根的 native-version.txt（与 CI 共用同一个来源）。
param(
    [string]$Version = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($Version)) {
    $Version = (Get-Content (Join-Path $root 'native-version.txt') -Raw).Trim()
}

$dest = Join-Path $root 'third_party/quirewise'
New-Item -ItemType Directory -Force -Path $dest | Out-Null

$url = "https://github.com/LumaLeaf/lumaleaf-engine/releases/download/$Version/quirewise.dll"
$out = Join-Path $dest 'quirewise.dll'
Write-Host "GET $url"
try {
    Invoke-WebRequest -Uri $url -OutFile $out -UseBasicParsing
} catch {
    Write-Host "release asset unavailable, falling back to the latest workflow artifact"
    gh run download -R LumaLeaf/lumaleaf-engine -n quirewise-win-x64 -D $dest
}
Get-ChildItem $dest | Format-Table Name, Length
