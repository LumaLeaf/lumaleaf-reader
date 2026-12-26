[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$')]
    [string]$Version,
    [string]$OutputDir = 'build/distribution'
)

[Console]::InputEncoding = [Console]::OutputEncoding = $OutputEncoding = [Text.UTF8Encoding]::new($false)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = (Resolve-Path -LiteralPath "$PSScriptRoot/..").Path
$source = "$root/build/windows/x64/runner/Release"
$output = (New-Item -ItemType Directory -Path $OutputDir -Force).FullName
$readerVersion = (Get-Content -LiteralPath "$source/data/reader-version.txt" -Raw).Trim()
if ($Version -cne "v$readerVersion") { throw "Release tag does not match reader version $readerVersion." }
if (Test-Path -LiteralPath "$source/lumaleaf-installed.marker") { throw 'Expected a clean portable build.' }

# Check the upstream payload before it is wrapped into the installer and ZIP.
# Keep this version table in step with tools/preview.py, tools/fetch_native.ps1
# and windows/CMakeLists.txt.
$native = (Get-Content -LiteralPath "$root/native-version.txt" -Raw).Trim()
if ($native -cnotmatch '^native-v0\.2\.(0|[1-9][0-9]*)$') { throw "Unsupported native release: $native" }
if (-not (@('native-v0.2.5', 'native-v0.2.6', 'native-v0.2.7', 'native-v0.2.8') -ccontains $native)) {
    throw "Unreviewed native release: $native"
}
$expectsNotices = @('native-v0.2.7', 'native-v0.2.8') -ccontains $native
$assets = "$root/third_party/quirewise"
$dllPath = "$assets/quirewise.dll"
if (-not (Test-Path -LiteralPath $dllPath -PathType Leaf)) { throw 'Missing third_party/quirewise/quirewise.dll.' }
$expectedDll = (Get-FileHash -LiteralPath $dllPath -Algorithm SHA256).Hash.ToLowerInvariant()
if ((Get-FileHash -LiteralPath "$source/quirewise.dll" -Algorithm SHA256).Hash.ToLowerInvariant() -ne $expectedDll) {
    throw 'The bundled Quirewise DLL is stale. Rebuild Windows before packaging.'
}
foreach ($file in @('data/licenses/LICENSE', 'data/licenses/NOTICE', 'data/licenses/MIT.txt')) {
    if (-not (Test-Path -LiteralPath "$source/$file" -PathType Leaf)) {
        throw "The build is missing $file. Rebuild Windows before packaging."
    }
}

# The downloaded manifest anchors the vendored files. tools/fetch_native.ps1
# already checked this manifest against the GitHub release; packaging refuses a
# manifest or file set that drifted after that.
$manifest = "$assets/SHA256SUMS"
if (-not (Test-Path -LiteralPath $manifest -PathType Leaf)) { throw 'Missing third_party/quirewise/SHA256SUMS.' }
$bytes = [IO.File]::ReadAllBytes($manifest)
if ($bytes.Length -le 0) { throw 'SHA256SUMS is empty.' }
foreach ($byte in $bytes) { if ($byte -gt 127) { throw 'SHA256SUMS is not ASCII.' } }
$text = [Text.Encoding]::ASCII.GetString($bytes)
if ($text.Contains("`r") -or -not $text.EndsWith("`n")) { throw 'SHA256SUMS has malformed line endings.' }
$lines = $text.Substring(0, $text.Length - 1).Split("`n")
$names = if ($expectsNotices) { @('quirewise.dll', 'libquirewise.so', 'NOTICES.txt') } else { @('quirewise.dll', 'libquirewise.so') }
if ($lines.Count -ne $names.Count) { throw 'SHA256SUMS has an unexpected number of entries.' }
$declared = @{}
for ($i = 0; $i -lt $lines.Count; $i++) {
    if ($lines[$i] -cnotmatch '^([0-9a-f]{64})  ([A-Za-z0-9][A-Za-z0-9._-]*)$') {
        throw "Malformed SHA256SUMS line $($i + 1)."
    }
    $value = $Matches[1]
    $name = $Matches[2]
    if ($name -cne $names[$i]) { throw "Unexpected SHA256SUMS entry $($i + 1)." }
    $declared[$name] = $value
}
if ($declared['quirewise.dll'] -cne $expectedDll) {
    throw 'third_party/quirewise/quirewise.dll does not match SHA256SUMS.'
}

$noticesHash = $null
if ($expectsNotices) {
    $upstreamNotices = "$assets/NOTICES.txt"
    if (-not (Test-Path -LiteralPath $upstreamNotices -PathType Leaf)) {
        throw 'Missing third_party/quirewise/NOTICES.txt.'
    }
    $noticesHash = (Get-FileHash -LiteralPath $upstreamNotices -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($noticesHash -cne $declared['NOTICES.txt']) {
        throw 'third_party/quirewise/NOTICES.txt does not match SHA256SUMS.'
    }
    $packagedNotices = "$source/data/licenses/quirewise/NOTICES.txt"
    if (-not (Test-Path -LiteralPath $packagedNotices -PathType Leaf)) {
        throw 'The build is missing data/licenses/quirewise/NOTICES.txt. Rebuild Windows before packaging.'
    }
    if ((Get-FileHash -LiteralPath $packagedNotices -Algorithm SHA256).Hash.ToLowerInvariant() -cne $noticesHash) {
        throw 'The bundled Quirewise NOTICES.txt is stale or modified. Rebuild Windows before packaging.'
    }
} elseif (Test-Path -LiteralPath "$source/data/licenses/quirewise/NOTICES.txt") {
    throw 'A legacy native build contains a stale Quirewise NOTICES.txt. Rebuild Windows before packaging.'
}

& "$root/windows/installer/build.ps1" -Version $Version -SourceDir $source -OutputDir $output -StagePortableRuntime
$base = "lumaleaf-reader-$Version-win-x64"
$archive = Join-Path $output "$base.zip"
if (Test-Path -LiteralPath $archive -PathType Leaf) { Remove-Item -LiteralPath $archive }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::CreateFromDirectory($source, $archive)

# The portable ZIP is what most users extract; prove the license payload is
# actually inside it and byte-identical to the verified upstream file.
$required = @('lumaleaf_reader.exe', 'flutter_windows.dll', 'quirewise.dll', 'data/app.so',
    'data/licenses/LICENSE', 'data/licenses/NOTICE', 'data/licenses/MIT.txt')
if ($expectsNotices) { $required += 'data/licenses/quirewise/NOTICES.txt' }
$zip = [IO.Compression.ZipFile]::OpenRead($archive)
try {
    $entryNames = @($zip.Entries | ForEach-Object { $_.FullName.Replace('\', '/') })
    foreach ($name in $required) {
        if (@($entryNames | Where-Object { $_ -ceq $name }).Count -ne 1) {
            throw "The ZIP does not contain exactly one $name entry."
        }
    }
    $noticesEntries = @($zip.Entries | Where-Object { $_.FullName.Replace('\', '/') -imatch '(^|/)notices\.txt$' })
    $expectedNotices = if ($expectsNotices) { 1 } else { 0 }
    if ($noticesEntries.Count -ne $expectedNotices) {
        throw "The ZIP contains $($noticesEntries.Count) NOTICES.txt entries; expected $expectedNotices."
    }
    if ($expectsNotices) {
        if ($noticesEntries[0].FullName.Replace('\', '/') -cne 'data/licenses/quirewise/NOTICES.txt') {
            throw 'The ZIP does not store the Quirewise NOTICES.txt at data/licenses/quirewise/NOTICES.txt.'
        }
        $stream = $noticesEntries[0].Open()
        try {
            $sha = [System.Security.Cryptography.SHA256]::Create()
            try { $digestBytes = $sha.ComputeHash($stream) } finally { $sha.Dispose() }
        } finally { $stream.Dispose() }
        $zipHash = ([BitConverter]::ToString($digestBytes) -replace '-', '').ToLowerInvariant()
        if ($zipHash -cne $noticesHash) {
            throw 'The Quirewise NOTICES.txt inside the ZIP differs from the verified upstream file.'
        }
    }
} finally {
    $zip.Dispose()
}

function Get-ReleaseAsset([string]$Name) {
    $file = Get-Item -LiteralPath "$output/$Name"
    return [ordered]@{
        url = "https://github.com/LumaLeaf/lumaleaf-reader/releases/download/$Version/$Name"
        sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        size = $file.Length
    }
}

# Keep the ZIP fields at the top level for existing clients.
$manifest = Get-ReleaseAsset "$base.zip"
$manifest.version = $Version
$manifest.native = $native
$manifest.installer = Get-ReleaseAsset "$base-setup.exe"
$json = $manifest | ConvertTo-Json -Depth 3
[IO.File]::WriteAllText("$output/latest.json", $json, [Text.UTF8Encoding]::new($false))
Write-Host $json
