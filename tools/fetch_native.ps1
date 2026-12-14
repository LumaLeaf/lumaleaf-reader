# 拉取 CI 构建的 native 库到 third_party/quirewise。
# 版本来自仓库根的 native-version.txt（与 CI 共用同一个来源）。
param(
    [string]$Version = '',
    [string]$Sha256 = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($Version)) {
    $Version = (Get-Content (Join-Path $root 'native-version.txt') -Raw).Trim()
}

if ($Version -cnotmatch '^native-v0\.2\.(0|[1-9][0-9]*)$') { throw 'Invalid native release tag.' }
if (-not $Sha256) {
    $uri = "https://api.github.com/repos/Quirewise/quirewise-pdf-sdk/releases/tags/$Version"
    $release = Invoke-RestMethod -Uri $uri
    $asset = @($release.assets | Where-Object { $_.name -ceq 'quirewise.dll' })
    if ($asset.Count -ne 1 -or $asset[0].digest -cnotmatch '^sha256:([a-f0-9]{64})$') {
        throw 'Expected one DLL with a GitHub SHA-256 digest.'
    }
    $Sha256 = $Matches[1]
}
if ($Sha256 -notmatch '^[a-f0-9]{64}$') { throw 'Invalid SHA-256 digest.' }
$dest = Join-Path $root 'third_party/quirewise'
New-Item -ItemType Directory -Force -Path $dest | Out-Null

$url = "https://github.com/Quirewise/quirewise-pdf-sdk/releases/download/$Version/quirewise.dll"
$out = Join-Path $dest 'quirewise.dll'
Write-Host "GET $url"
$pending = "$out.$PID.part"
try {
    Invoke-WebRequest -Uri $url -OutFile $pending -UseBasicParsing
    if ((Get-FileHash -LiteralPath $pending -Algorithm SHA256).Hash -ne $Sha256) {
        throw 'Native DLL checksum mismatch.'
    }
    Move-Item -LiteralPath $pending -Destination $out -Force
} finally {
    if (Test-Path -LiteralPath $pending) { Remove-Item -LiteralPath $pending }
}
Get-ChildItem $dest | Format-Table Name, Length
