[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidatePattern('^v?(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$')]
    [string]$Version,
    [Parameter(Mandatory)][string]$SourceDir,
    [Parameter(Mandatory)][string]$OutputDir,
    [switch]$TestBuild,
    [ValidatePattern('^[A-Za-z0-9._-]+$')][string]$TestAppId,
    [ValidatePattern('^[A-Za-z0-9._-]+$')][string]$TestTag,
    [switch]$StagePortableRuntime
)

[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$OutputEncoding = [Text.UTF8Encoding]::new($false)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$root = (Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path
$source = (Resolve-Path -LiteralPath $SourceDir).Path
$target = (New-Item -ItemType Directory -Path $OutputDir -Force).FullName
$tools = (New-Item -ItemType Directory -Path "$root/build/installer-tools" -Force).FullName
$number = $Version -replace '^v', ''
$exe = Join-Path $source 'lumaleaf_reader.exe'
foreach ($file in @('lumaleaf_reader.exe', 'flutter_windows.dll', 'quirewise.dll',
    'data/app.so', 'data/icudtl.dat', 'data/flutter_assets/AssetManifest.bin')) {
    if (-not (Test-Path -LiteralPath (Join-Path $source $file) -PathType Leaf)) {
        throw "Incomplete release directory. Missing $file"
    }
}
if ((Get-Item -LiteralPath $exe).VersionInfo.ProductVersion -ne $number) {
    throw "The reader executable's ProductVersion must match $number. Rebuild Flutter first."
}

# The current native pin requires its upstream NOTICES.txt to be staged next
# to the other license texts. An older stable source used as the upgrade
# baseline in test.ps1 carries a different DLL and is not held to this pin.
# Keep this version table in step with tools/fetch_native.ps1,
# tools/package_release.ps1 and windows/CMakeLists.txt.
$native = (Get-Content -LiteralPath "$root/native-version.txt" -Raw).Trim()
$requiresNotices = @('native-v0.2.7', 'native-v0.2.8') -ccontains $native
$assets = Join-Path $root 'third_party/quirewise'
$expectedDll = (Get-FileHash -LiteralPath (Join-Path $assets 'quirewise.dll') -Algorithm SHA256).Hash
$sourceDll = (Get-FileHash -LiteralPath (Join-Path $source 'quirewise.dll') -Algorithm SHA256).Hash
$stagedNotices = Join-Path $source 'data/licenses/quirewise/NOTICES.txt'
if ($sourceDll -eq $expectedDll) {
    if ($requiresNotices) {
        $upstreamNotices = Join-Path $assets 'NOTICES.txt'
        if (-not (Test-Path -LiteralPath $upstreamNotices -PathType Leaf)) {
            throw 'Missing third_party/quirewise/NOTICES.txt for the pinned native release.'
        }
        if (-not (Test-Path -LiteralPath $stagedNotices -PathType Leaf)) {
            throw 'Incomplete release directory. Missing data/licenses/quirewise/NOTICES.txt'
        }
        if ((Get-FileHash -LiteralPath $stagedNotices -Algorithm SHA256).Hash -ne
            (Get-FileHash -LiteralPath $upstreamNotices -Algorithm SHA256).Hash) {
            throw 'The staged Quirewise NOTICES.txt differs from the verified upstream file.'
        }
    } elseif (Test-Path -LiteralPath $stagedNotices) {
        throw 'A legacy native build contains a stale Quirewise NOTICES.txt.'
    }
}
foreach ($file in @('data/licenses/LICENSE', 'data/licenses/NOTICE', 'data/licenses/MIT.txt')) {
    if (-not (Test-Path -LiteralPath (Join-Path $source $file) -PathType Leaf)) {
        throw "Incomplete release directory. Missing $file"
    }
}

function Get-VerifiedDownload([string]$Url, [string]$File, [string]$Digest) {
    if (-not (Test-Path -LiteralPath $File) -or (Get-FileHash -LiteralPath $File).Hash -ne $Digest) {
        Invoke-WebRequest -Uri $Url -OutFile $File -UseBasicParsing
        if ((Get-FileHash -LiteralPath $File).Hash -ne $Digest) {
            throw "SHA-256 mismatch for $File"
        }
    }
}

# Keep the pinned compiler portable, without adding shortcuts or a system installation.
$compiler = "$tools/inno6/ISCC.exe"
if (-not (Test-Path -LiteralPath $compiler) -or
    (Get-FileHash -LiteralPath $compiler).Hash -ne 'f02fa0e5f237b47d7ed1edae9b991866ec94fe02af61eb6a73e94f92fe8e0604') {
    $bootstrap = "$tools/innosetup-6.7.4.exe"
    Get-VerifiedDownload 'https://github.com/jrsoftware/issrc/releases/download/is-6_7_4/innosetup-6.7.4.exe' `
        $bootstrap 'a549929319f9120716677c685535ca4671e4b937b5fdc87e2585f32d8eb30e8c'
    $signature = Get-AuthenticodeSignature -LiteralPath $bootstrap
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notlike 'CN=Pyrsys B.V.,*') {
        throw 'Inno Setup publisher verification failed.'
    }
    $arguments = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER',
        '/PORTABLE=1', '/NOICONS', '/TASKS=""', "/DIR=`"$tools\inno6`"")
    $process = Start-Process -FilePath $bootstrap -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden
    if ($process.ExitCode -ne 0) { throw "Inno Setup bootstrap failed ($($process.ExitCode))." }
}
$language = "$tools/ChineseSimplified.isl"
Get-VerifiedDownload 'https://raw.githubusercontent.com/jrsoftware/issrc/is-6_7_4/Files/Languages/Unofficial/ChineseSimplified.isl' `
    $language '7d544b9bb1d142cfa11f2e5d3cc8abe2e55f8e066c5124e3772675aa236e1278'

# Prefer an app-local CRT already staged with the portable release.
$runtime = @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')
$crt = $source
if ($runtime | Where-Object { -not (Test-Path -LiteralPath "$source/$_") }) {
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $vs) { throw 'Visual Studio x64 C++ tools are required to locate the redistributable runtime.' }
    $paths = Get-ChildItem -Path "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" -Directory |
        Sort-Object { [version]$_.Parent.Parent.Name } -Descending
    $crt = ($paths | Select-Object -First 1).FullName
}
foreach ($file in $runtime) {
    if (-not (Test-Path -LiteralPath "$crt/$file" -PathType Leaf)) { throw "Missing x64 runtime $file" }
    if ($StagePortableRuntime -and $crt -ne $source) {
        Copy-Item -LiteralPath "$crt/$file" -Destination $source -Force
    }
}

$baseName = "lumaleaf-reader-v$number-win-x64-setup"
$defines = @("/DReaderVersion=$number", "/DReleaseDir=$source", "/DCrtDir=$crt", "/DChineseMessages=$language")
if ($TestBuild) {
    $defines += '/DIsolatedTest=1'
    if ($TestAppId) {
        $defines += "/DTestAppId=$TestAppId"
    }
    if ($TestTag) {
        $baseName += "-isolated-test-$TestTag"
    } else {
        $baseName += '-isolated-test'
    }
} elseif ($TestAppId -or $TestTag) {
    throw 'TestAppId and TestTag are only valid with TestBuild.'
}
& $compiler '/Q' @defines "/O$target" "/F$baseName" "$PSScriptRoot/reader.iss"
if ($LASTEXITCODE -ne 0) { throw "ISCC failed ($LASTEXITCODE)." }
$result = Get-Item -LiteralPath "$target/$baseName.exe"
Write-Host "Built $($result.FullName) ($($result.Length) bytes)"
