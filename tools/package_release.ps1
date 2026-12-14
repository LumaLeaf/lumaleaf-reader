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
$expectedDll = (Get-FileHash -LiteralPath "$root/third_party/quirewise/quirewise.dll").Hash
if ((Get-FileHash -LiteralPath "$source/quirewise.dll").Hash -ne $expectedDll) {
    throw 'The bundled Quirewise DLL is stale. Rebuild Windows before packaging.'
}

& "$root/windows/installer/build.ps1" -Version $Version -SourceDir $source -OutputDir $output -StagePortableRuntime
$base = "lumaleaf-reader-$Version-win-x64"
$archive = Join-Path $output "$base.zip"
if (Test-Path -LiteralPath $archive -PathType Leaf) { Remove-Item -LiteralPath $archive }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::CreateFromDirectory($source, $archive)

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
$manifest.native = (Get-Content -LiteralPath "$root/native-version.txt" -Raw).Trim()
$manifest.installer = Get-ReleaseAsset "$base-setup.exe"
$json = $manifest | ConvertTo-Json -Depth 3
[IO.File]::WriteAllText("$output/latest.json", $json, [Text.UTF8Encoding]::new($false))
Write-Host $json
