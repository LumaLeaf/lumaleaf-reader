[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OldSourceDir,
    [Parameter(Mandatory)][string]$NewSourceDir
)

[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$OutputEncoding = [Text.UTF8Encoding]::new($false)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# No publication artifacts are executed here. Build two installers with their
# own AppId, with shortcuts, file associations and reader launch disabled.
$old = (Resolve-Path -LiteralPath $OldSourceDir).Path
$new = (Resolve-Path -LiteralPath $NewSourceDir).Path
$oldVersion = (Get-Item -LiteralPath "$old/lumaleaf_reader.exe").VersionInfo.ProductVersion
$newVersion = (Get-Item -LiteralPath "$new/lumaleaf_reader.exe").VersionInfo.ProductVersion
if ([version]$oldVersion -ge [version]$newVersion) { throw 'Expected two ascending reader versions.' }
$native = (Get-Content -LiteralPath "$PSScriptRoot/../../native-version.txt" -Raw).Trim()
if ((@('native-v0.2.7', 'native-v0.2.8') -ccontains $native) -and
    -not (Test-Path -LiteralPath "$new/data/licenses/quirewise/NOTICES.txt" -PathType Leaf)) {
    throw "The new build is missing data/licenses/quirewise/NOTICES.txt for $native."
}
$workspace = (New-Item -ItemType Directory -Path "$PSScriptRoot/../../build/installer-qa/Run $([guid]::NewGuid())").FullName
$app = Join-Path $workspace 'Reader Test'
$silent = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART')

function New-TestSetup([string]$Source, [string]$Version) {
    & "$PSScriptRoot/build.ps1" -SourceDir $Source -Version $Version -OutputDir $workspace -TestBuild | Out-Host
    return (Get-Item -LiteralPath "$workspace/lumaleaf-reader-v$Version-win-x64-setup-isolated-test.exe").FullName
}

function Invoke-TestSetup([string]$Setup, [string]$Step, [int]$Expected = 0) {
    $log = Join-Path $workspace "$Step.log"
    $arguments = $silent + @('/LANG=zh', "/DIR=`"$app`"", "/LOG=`"$log`"")
    $result = Start-Process -FilePath $Setup -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden
    if ($result.ExitCode -ne $Expected) { throw "$Step returned $($result.ExitCode). Inspect $log" }
    Write-Host "$Step returned $Expected as expected."
}

function Assert-TestPayload([string]$Source) {
    if (Test-Path -LiteralPath "$Source/data/reader-version.txt") {
        $version = (Get-Item -LiteralPath "$app/lumaleaf_reader.exe").VersionInfo.ProductVersion
        if ((Get-Content -LiteralPath "$app/data/reader-version.txt" -Raw).Trim() -ne $version) {
            throw 'Installed update checker has the wrong version.'
        }
    }
    foreach ($file in @('lumaleaf_reader.exe', 'flutter_windows.dll', 'quirewise.dll', 'data/app.so')) {
        if ((Get-FileHash -LiteralPath "$Source/$file").Hash -ne (Get-FileHash -LiteralPath "$app/$file").Hash) {
            throw "Payload mismatch for $file"
        }
    }
    foreach ($file in @('data/licenses/LICENSE', 'data/licenses/NOTICE', 'data/licenses/MIT.txt')) {
        if ((Get-FileHash -LiteralPath "$Source/$file").Hash -ne (Get-FileHash -LiteralPath "$app/$file").Hash) {
            throw "License payload mismatch for $file"
        }
    }
    $sourceNotices = "$Source/data/licenses/quirewise/NOTICES.txt"
    $appNotices = "$app/data/licenses/quirewise/NOTICES.txt"
    if ((Test-Path -LiteralPath $sourceNotices) -ne (Test-Path -LiteralPath $appNotices)) {
        throw 'The installed Quirewise NOTICES.txt does not match the release.'
    }
    if ((Test-Path -LiteralPath $sourceNotices) -and
        ((Get-FileHash -LiteralPath $sourceNotices).Hash -ne (Get-FileHash -LiteralPath $appNotices).Hash)) {
        throw 'The installed Quirewise NOTICES.txt differs from the release.'
    }
    foreach ($file in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll', 'unins000.exe', 'lumaleaf-installed.marker')) {
        if (-not (Test-Path -LiteralPath "$app/$file" -PathType Leaf)) { throw "Missing $file" }
    }
    if ((Test-Path -LiteralPath "$Source/native_assets.json") -ne (Test-Path -LiteralPath "$app/native_assets.json")) {
        throw 'The installed Flutter native asset manifest does not match the release.'
    }
}

$first = New-TestSetup $old $oldVersion
$second = New-TestSetup $new $newVersion
Invoke-TestSetup $first 'install'
Assert-TestPayload $old
$sentinel = Join-Path $app 'keep-me.txt'
[IO.File]::WriteAllText($sentinel, 'user file', [Text.UTF8Encoding]::new($false))
Invoke-TestSetup $second 'upgrade'
Assert-TestPayload $new
Remove-Item -LiteralPath "$app/quirewise.dll"
if (Test-Path -LiteralPath "$app/data/licenses/quirewise/NOTICES.txt") {
    Remove-Item -LiteralPath "$app/data/licenses/quirewise/NOTICES.txt"
}
Invoke-TestSetup $second 'repair'
Assert-TestPayload $new
# Inno Setup exit code 7 indicates PrepareToInstall refused to continue.
Invoke-TestSetup $first 'downgrade' 7
Assert-TestPayload $new
$uninstall = Start-Process -FilePath "$app/unins000.exe" -ArgumentList $silent -Wait -PassThru -WindowStyle Hidden
if ($uninstall.ExitCode -ne 0) { throw "Uninstall failed ($($uninstall.ExitCode))." }
if ([IO.File]::ReadAllText($sentinel) -ne 'user file') { throw 'Uninstall changed an unrelated file.' }
if (Get-ChildItem -LiteralPath $app -Recurse -File -Force | Where-Object { $_.FullName -ne $sentinel }) {
    throw "Unexpected installed files after uninstall in $app"
}
Write-Host "Passed installer checks for $oldVersion -> $newVersion. Logs are in $workspace"
