# Fetch the verified native library into third_party/quirewise.
# The version comes from native-version.txt unless -Version is supplied.
# Both the normal path and the preview path (-Sha256, the DLL digest chosen by
# tools/preview.py) read the release metadata, check SHA256SUMS and the
# published files against it, and only then replace third_party/quirewise as a
# single set. A failed or interrupted run never mixes old and new files.
param(
    [string]$Version = '',
    [string]$Sha256 = '',
    [string]$NoticesSha256 = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = Split-Path -Parent $PSScriptRoot
$repo = 'Quirewise/quirewise-pdf-sdk'

# Checksum layouts actually published for the reviewed native releases. Keep
# this table in step with tools/preview.py and windows/CMakeLists.txt:
# native-v0.2.5 and native-v0.2.6 (ABI 2) publish two entries; native-v0.2.7
# and native-v0.2.8 (ABI 3) also publish NOTICES.txt. A tag outside this table
# stops the download until its published layout has been reviewed.
$reviewed = [ordered]@{
    'native-v0.2.5' = @('quirewise.dll', 'libquirewise.so')
    'native-v0.2.6' = @('quirewise.dll', 'libquirewise.so')
    'native-v0.2.7' = @('quirewise.dll', 'libquirewise.so', 'NOTICES.txt')
    'native-v0.2.8' = @('quirewise.dll', 'libquirewise.so', 'NOTICES.txt')
}

if ([string]::IsNullOrWhiteSpace($Version)) {
    $Version = (Get-Content (Join-Path $root 'native-version.txt') -Raw).Trim()
}
if ($Version -cnotmatch '^native-v0\.2\.(0|[1-9][0-9]*)$') { throw 'Invalid native release tag.' }
if (-not ($reviewed.Keys -ccontains $Version)) {
    throw "Unsupported native release layout: $Version"
}
if ($Sha256) {
    $Sha256 = $Sha256.Trim()
    if ($Sha256 -cnotmatch '^[0-9a-f]{64}$') { throw 'Invalid SHA-256 digest.' }
}
if ($NoticesSha256) {
    $NoticesSha256 = $NoticesSha256.Trim()
    if ($NoticesSha256 -cnotmatch '^[0-9a-f]{64}$') { throw 'Invalid NOTICES SHA-256 digest.' }
}

$files = @($reviewed[$Version])
$downloads = @('quirewise.dll')
if ($files -ccontains 'NOTICES.txt') { $downloads += 'NOTICES.txt' }
$downloads += 'SHA256SUMS'
$expectedAssets = @($files + 'SHA256SUMS')

function Get-ReleaseJson([string]$Tag) {
    $api = "https://api.github.com/repos/$repo/releases/tags/$Tag"
    # Windows PowerShell's .NET HTTP stack can be rejected by the API in some
    # environments, so use the system curl or the authenticated gh CLI first.
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl) {
        $raw = & $curl.Source --fail --silent --show-error --location --max-time 60 `
            --header 'Accept: application/vnd.github+json' `
            --header 'User-Agent: lumaleaf-reader-fetch-native' $api 2>$null
        if ($LASTEXITCODE -eq 0 -and $raw) { return (($raw -join "`n") | ConvertFrom-Json) }
    }
    $gh = Get-Command gh -ErrorAction SilentlyContinue
    if ($gh) {
        $raw = & $gh.Source api $api --header 'Accept: application/vnd.github+json' 2>$null
        if ($LASTEXITCODE -eq 0 -and $raw) { return (($raw -join "`n") | ConvertFrom-Json) }
    }
    return Invoke-RestMethod -Uri $api -Headers @{
        'User-Agent' = 'lumaleaf-reader-fetch-native'
        'Accept' = 'application/vnd.github+json'
    }
}

$release = Get-ReleaseJson $Version
if ($null -eq $release) { throw 'Empty native release metadata.' }
if ($release.tag_name -cne $Version) { throw 'Release tag does not match.' }
if (-not ($release.draft -eq $false -and $release.prerelease -eq $false)) {
    throw 'Only published stable native releases are accepted.'
}
if ($release.url -cnotmatch '^https://api\.github\.com/repos/Quirewise/quirewise-pdf-sdk/releases/[0-9]+$') {
    throw 'Unexpected release source.'
}
if ($release.html_url -cne "https://github.com/$repo/releases/tag/$Version") {
    throw 'Unexpected release page.'
}

$assetNames = @($release.assets | ForEach-Object { $_.name })
if ($assetNames.Count -ne $expectedAssets.Count) {
    throw "Native release $Version has an unexpected set of assets."
}
foreach ($name in $expectedAssets) {
    if (@($assetNames | Where-Object { $_ -ceq $name }).Count -ne 1) {
        throw "Expected exactly one $name asset in $Version."
    }
}

$digests = @{}
$sizes = @{}
foreach ($name in $expectedAssets) {
    $item = @($release.assets | Where-Object { $_.name -ceq $name })[0]
    if ($item.state -cne 'uploaded') { throw "$name is not uploaded." }
    if ($item.digest -cnotmatch '^sha256:([0-9a-f]{64})$') { throw "Missing verified digest: $name" }
    if ($item.browser_download_url -cne "https://github.com/$repo/releases/download/$Version/$name") {
        throw "Unexpected download source: $name"
    }
    if ($item.url -cnotmatch '^https://api\.github\.com/repos/Quirewise/quirewise-pdf-sdk/releases/assets/[0-9]+$') {
        throw "Unexpected asset source: $name"
    }
    if ($item.size -le 0) { throw "Missing asset size: $name" }
    $digests[$name] = $item.digest.Substring(7)
    $sizes[$name] = [long]$item.size
}
if ($Sha256 -and $Sha256 -cne $digests['quirewise.dll']) {
    throw 'The supplied DLL digest does not match the GitHub release.'
}
if ($NoticesSha256) {
    if (-not $digests.ContainsKey('NOTICES.txt')) {
        throw 'The supplied NOTICES digest requires a release that publishes NOTICES.txt.'
    }
    if ($NoticesSha256 -cne $digests['NOTICES.txt']) {
        throw 'The supplied NOTICES digest does not match the GitHub release.'
    }
}

$dest = Join-Path $root 'third_party/quirewise'
$work = Join-Path $root 'build'
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest), $work | Out-Null
$token = "$PID-$([guid]::NewGuid().ToString('N'))"
$staging = Join-Path $work "quirewise-stage-$token"
$backup = Join-Path $work "quirewise-backup-$token"

# Recover a swap interrupted between moving the old set away and moving the
# verified set in; otherwise remove stale work directories from earlier runs.
$backups = @(Get-ChildItem -LiteralPath $work -Force -Directory -Filter 'quirewise-backup-*' `
    -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)
if (-not (Test-Path -LiteralPath $dest -PathType Container) -and $backups.Count -gt 0) {
    Write-Host "Restoring the previous native set after an interrupted swap: $($backups[0].Name)"
    Move-Item -LiteralPath $backups[0].FullName -Destination $dest
    $backups = @($backups | Select-Object -Skip 1)
}
foreach ($stale in @(Get-ChildItem -LiteralPath $work -Force -Directory -Filter 'quirewise-stage-*' `
        -ErrorAction SilentlyContinue)) {
    Remove-Item -LiteralPath $stale.FullName -Recurse -Force -ErrorAction SilentlyContinue
}
foreach ($stale in $backups) {
    Remove-Item -LiteralPath $stale.FullName -Recurse -Force -ErrorAction SilentlyContinue
}

function Save-ReleaseAsset([string]$Name) {
    $target = Join-Path $staging $Name
    $url = "https://github.com/$repo/releases/download/$Version/$Name"
    Write-Host "GET $url"
    $saved = $false
    for ($attempt = 1; $attempt -le 3 -and -not $saved; $attempt++) {
        if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue }
        try {
            Invoke-WebRequest -Uri $url -OutFile $target -UseBasicParsing
            $saved = $true
        } catch {
            Write-Warning "Attempt $attempt failed for ${Name}: $($_.Exception.Message)"
            if ($attempt -lt 3) { Start-Sleep -Seconds (3 * $attempt) }
        }
    }
    if (-not $saved) {
        $gh = Get-Command gh -ErrorAction SilentlyContinue
        if ($gh) {
            Write-Warning "Trying the GitHub CLI fallback for $Name."
            & $gh.Source release download $Version -R $repo -p $Name --dir $staging --clobber
            if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $target -PathType Leaf)) { $saved = $true }
        }
    }
    if (-not $saved) { throw "Could not download $Name." }
    if ((Get-Item -LiteralPath $target).Length -ne $sizes[$Name]) {
        throw "$Name size does not match the GitHub release."
    }
    if ((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant() -cne $digests[$Name]) {
        throw "$Name checksum mismatch."
    }
}

$movedOld = $false
try {
    New-Item -ItemType Directory -Force -Path $staging | Out-Null
    foreach ($name in $downloads) { Save-ReleaseAsset $name }

    # Check the downloaded manifest itself, then every declared entry. The
    # files above were already compared with the asset digests from GitHub, so
    # both sides of this comparison are anchored to the same release.
    $bytes = [IO.File]::ReadAllBytes((Join-Path $staging 'SHA256SUMS'))
    if ($bytes.Length -ne $sizes['SHA256SUMS']) { throw 'SHA256SUMS size does not match the GitHub release.' }
    foreach ($byte in $bytes) { if ($byte -gt 127) { throw 'SHA256SUMS is not ASCII.' } }
    $text = [Text.Encoding]::ASCII.GetString($bytes)
    if ($text.Contains("`r")) { throw 'SHA256SUMS must use LF line endings.' }
    if (-not $text.EndsWith("`n")) { throw 'SHA256SUMS must end with a newline.' }
    $lines = $text.Substring(0, $text.Length - 1).Split("`n")
    if ($lines.Count -ne $files.Count) { throw "SHA256SUMS must declare exactly $($files.Count) files." }
    for ($i = 0; $i -lt $files.Count; $i++) {
        if ($lines[$i] -cnotmatch '^([0-9a-f]{64})  ([A-Za-z0-9][A-Za-z0-9._-]*)$') {
            throw "Malformed SHA256SUMS line $($i + 1)."
        }
        $value = $Matches[1]
        $name = $Matches[2]
        if ($name -cne $files[$i]) { throw "Unexpected SHA256SUMS entry $($i + 1)." }
        if ($value -cne $digests[$name]) {
            throw "SHA256SUMS does not match the GitHub release for $name."
        }
    }

    # Swap the complete set. If moving the verified set into place fails, put
    # the previous set back so the directory never contains a mix.
    try {
        if (Test-Path -LiteralPath $dest) {
            Move-Item -LiteralPath $dest -Destination $backup
            $movedOld = $true
        }
        Move-Item -LiteralPath $staging -Destination $dest
        $staging = $null
        if ($movedOld) {
            Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction SilentlyContinue
            if (Test-Path -LiteralPath $backup) {
                Write-Warning "Kept the previous native set in $backup because it is still in use."
            }
            $movedOld = $false
        }
    } catch {
        if ($movedOld -and -not (Test-Path -LiteralPath $dest) -and (Test-Path -LiteralPath $backup)) {
            Move-Item -LiteralPath $backup -Destination $dest
            $movedOld = $false
        }
        throw
    }
} finally {
    if ($staging -and (Test-Path -LiteralPath $staging)) {
        Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
    }
    if ($movedOld -and -not (Test-Path -LiteralPath $dest) -and (Test-Path -LiteralPath $backup)) {
        try { Move-Item -LiteralPath $backup -Destination $dest }
        catch { Write-Warning "Could not restore the previous native set from $backup" }
    }
}

$present = @(Get-ChildItem -LiteralPath $dest -File -Force | ForEach-Object { $_.Name } | Sort-Object)
$expectedPresent = @($downloads | Sort-Object)
if (($present -join '|') -cne ($expectedPresent -join '|')) {
    throw 'Unexpected files in third_party/quirewise after install.'
}
Get-ChildItem -LiteralPath $dest -File | Sort-Object Name | ForEach-Object {
    $hash = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($downloads -ccontains $_.Name -and $hash -cne $digests[$_.Name]) {
        throw "Installed $($_.Name) does not match the verified release."
    }
    "{0}`t{1}`t{2}" -f $_.Name, $_.Length, $hash
}
