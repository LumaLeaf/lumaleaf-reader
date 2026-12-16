[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourceDir,
    [string]$Version
)

[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$OutputEncoding = [Text.UTF8Encoding]::new($false)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# This check never touches the real .pdf association. Both installers use a
# throwaway HKCU root, and the runner is not launched.
$root = (Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path
$source = (Resolve-Path -LiteralPath $SourceDir).Path
if (-not $Version) {
    $Version = (Get-Item -LiteralPath "$source/lumaleaf_reader.exe").VersionInfo.ProductVersion
}
if ($Version -notmatch '^\d+\.\d+\.\d+$') { throw "Unexpected version: $Version" }
$workspace = (New-Item -ItemType Directory -Path "$root/build/installer-qa/association $([guid]::NewGuid())" -Force).FullName
$testRoot = 'HKCU:\Software\LumaLeaf\ReaderIsolatedTest'
$silent = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/LANG=zh')

function Get-Value([string]$Path, [string]$Name) {
    try {
        $key = Get-Item -LiteralPath $Path -ErrorAction Stop
        return $key.GetValue($Name, $null)
    } catch {
        return $null
    }
}

function Set-Value([string]$Path, [string]$Name, [string]$Value) {
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -Path $Path -Force | Out-Null
    }
    New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType String -Force | Out-Null
}

function Set-DefaultValue([string]$Path, [string]$Value) {
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -Path $Path -Force -Value $Value | Out-Null
    } else {
        Set-Item -LiteralPath $Path -Value $Value
    }
}

function Get-RealState {
    return @{
        ProgId = (Test-Path -LiteralPath 'HKCU:\Software\Classes\LumaLeaf.Reader.PDF')
        Registered = Get-Value 'HKCU:\Software\RegisteredApplications' 'LumaLeaf Reader'
        OpenWith = Get-Value 'HKCU:\Software\Classes\.pdf\OpenWithProgids' 'LumaLeaf.Reader.PDF'
        UserChoice = Get-Value 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\.pdf\UserChoice' 'ProgId'
    }
}

function Assert-RealUnchanged([hashtable]$Before, [string]$Step) {
    $after = Get-RealState
    foreach ($key in @('ProgId', 'Registered', 'OpenWith', 'UserChoice')) {
        if ($Before[$key] -ne $after[$key]) {
            throw "$Step changed the real association state ($key)."
        }
    }
}

function Assert-Sentinels([string]$Step) {
    if ((Get-Value "$testRoot\RegisteredApplications" 'ThirdParty') -ne 'Software\ThirdParty\Capabilities') {
        throw "$Step removed the third-party registered application."
    }
    if ($null -eq (Get-Value "$testRoot\Classes\.pdf\OpenWithProgids" 'ThirdParty')) {
        throw "$Step removed the third-party Open with entry."
    }
    if ((Get-Value "$testRoot\Classes\ThirdParty.PDF\shell\open\command" '') -ne '"C:\Third Party\reader.exe" "%1"') {
        throw "$Step removed the third-party ProgID command."
    }
}

function Assert-Association([string]$Directory, [string]$Step) {
    $exe = Join-Path $Directory 'lumaleaf_reader.exe'
    if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw "$Step did not install the reader executable." }
    if ((Get-Value "$testRoot\RegisteredApplications" 'LumaLeaf Reader') -ne 'Software\LumaLeaf\ReaderIsolatedTest\Capabilities') {
        throw "$Step did not register the capabilities path."
    }
    if ((Get-Value "$testRoot\Capabilities" 'ApplicationName') -ne 'LumaLeaf Reader') {
        throw "$Step did not write ApplicationName."
    }
    if (-not (Get-Value "$testRoot\Capabilities" 'ApplicationDescription')) {
        throw "$Step did not write ApplicationDescription."
    }
    if ((Get-Value "$testRoot\Capabilities\FileAssociations" '.pdf') -ne 'LumaLeaf.Reader.PDF') {
        throw "$Step did not map .pdf to the stable ProgID."
    }
    if ((Get-Value "$testRoot\Capabilities" 'InstallPath') -ne $Directory) {
        throw "$Step did not record its install path for ownership checks."
    }
    if ((Get-Value "$testRoot\Classes\LumaLeaf.Reader.PDF\shell\open\command" '') -ne "`"$exe`" `"%1`"") {
        throw "$Step did not write a quoted open command for $exe."
    }
    if ((Get-Value "$testRoot\Capabilities" 'ApplicationIcon') -ne "`"$exe`",0") {
        throw "$Step did not preserve the application icon for $exe."
    }
    if ((Get-Value "$testRoot\Classes\LumaLeaf.Reader.PDF\DefaultIcon" '') -ne "`"$exe`",-102") {
        throw "$Step did not register the PDF document icon for $exe."
    }
    if ($null -eq (Get-Value "$testRoot\Classes\.pdf\OpenWithProgids" 'LumaLeaf.Reader.PDF')) {
        throw "$Step did not add the Open with candidate."
    }
}

function Assert-Removed([string]$Step) {
    if ($null -ne (Get-Value "$testRoot\RegisteredApplications" 'LumaLeaf Reader')) {
        throw "$Step left the registered application value."
    }
    if (Test-Path -LiteralPath "$testRoot\Capabilities") {
        throw "$Step left the capabilities key."
    }
    if (Test-Path -LiteralPath "$testRoot\Classes\LumaLeaf.Reader.PDF") {
        throw "$Step left the ProgID key."
    }
    if ($null -ne (Get-Value "$testRoot\Classes\.pdf\OpenWithProgids" 'LumaLeaf.Reader.PDF')) {
        throw "$Step left the Open with candidate."
    }
}

function New-Setup([string]$AppId, [string]$Tag) {
    & "$PSScriptRoot/build.ps1" -Version $Version -SourceDir $source -OutputDir $workspace -TestBuild -TestAppId $AppId -TestTag $Tag | Out-Host
    $setup = "$workspace/lumaleaf-reader-v$Version-win-x64-setup-isolated-test-$Tag.exe"
    if (-not (Test-Path -LiteralPath $setup)) { throw "Missing test setup $setup" }
    return $setup
}

function Invoke-Setup([string]$Setup, [string]$Directory, [string]$Step, [string[]]$Extra = @()) {
    $log = Join-Path $workspace "$Step.log"
    $arguments = $silent + @("/DIR=`"$Directory`"", "/LOG=`"$log`"") + $Extra
    $result = Start-Process -FilePath $Setup -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden
    if ($result.ExitCode -ne 0) { throw "$Step returned $($result.ExitCode). Inspect $log" }
}

function Invoke-Uninstall([string]$Directory, [string]$Step) {
    $log = Join-Path $workspace "$Step.log"
    $arguments = $silent + @("/LOG=`"$log`"")
    $result = Start-Process -FilePath "$Directory/unins000.exe" -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden
    if ($result.ExitCode -ne 0) { throw "$Step returned $($result.ExitCode). Inspect $log" }
}

$env:PYTHONUTF8 = '1'
python "$PSScriptRoot/verify_template.py"
if ($LASTEXITCODE -ne 0) { throw 'The installer template check failed.' }
$real = Get-RealState

if (Test-Path -LiteralPath $testRoot) {
    Remove-Item -LiteralPath $testRoot -Recurse -Force
}
Set-Value "$testRoot\RegisteredApplications" 'ThirdParty' 'Software\ThirdParty\Capabilities'
Set-Value "$testRoot\Classes\.pdf\OpenWithProgids" 'ThirdParty' ''
Set-DefaultValue "$testRoot\Classes\ThirdParty.PDF\shell\open\command" '"C:\Third Party\reader.exe" "%1"'

# Build the non-ASCII folder name from code points so Windows PowerShell 5.1
# does not depend on the script file's encoding.
$cn = ([string][char]0x5B89) + ([string][char]0x88C5)
$dirA = Join-Path $workspace ($cn + ' A\Reader A')
$dirB = Join-Path $workspace ($cn + ' B\Reader B')
$setupA = New-Setup 'LumaLeaf.Reader.InstallationTest.A' 'a'
$setupB = New-Setup 'LumaLeaf.Reader.InstallationTest.B' 'b'

Invoke-Setup $setupA $dirA 'install-a' @('/MERGETASKS=openwith')
Assert-Association $dirA 'Fresh install A'
Assert-Sentinels 'Fresh install A'
Assert-RealUnchanged $real 'Fresh install A'

Invoke-Setup $setupB $dirB 'install-b' @('/MERGETASKS=openwith')
Assert-Association $dirB 'Upgrade to B'
Assert-Sentinels 'Upgrade to B'
Assert-RealUnchanged $real 'Upgrade to B'

# The old copy no longer owns the command, so its uninstaller must leave B's
# candidate, icon, capabilities and shared values untouched.
Invoke-Uninstall $dirA 'uninstall-old-a'
Assert-Association $dirB 'Old copy uninstall'
Assert-Sentinels 'Old copy uninstall'
Assert-RealUnchanged $real 'Old copy uninstall'

# Reinstalling without the task is an explicit withdrawal of this app's own
# entries. Shared and third-party values survive.
Invoke-Setup $setupB $dirB 'withdraw-b' @('/MERGETASKS=!openwith')
Assert-Removed 'Withdraw registration'
Assert-Sentinels 'Withdraw registration'
Assert-RealUnchanged $real 'Withdraw registration'

Invoke-Setup $setupB $dirB 'restore-b' @('/MERGETASKS=openwith')
Assert-Association $dirB 'Restore registration'
Assert-Sentinels 'Restore registration'
Assert-RealUnchanged $real 'Restore registration'

Invoke-Uninstall $dirB 'uninstall-b'
Assert-Removed 'Uninstall B'
Assert-Sentinels 'Uninstall B'
Assert-RealUnchanged $real 'Uninstall B'

Remove-Item -LiteralPath $testRoot -Recurse -Force
$summary = @(
    "Association installer checks passed for $Version.",
    "Isolated root: $testRoot (removed)",
    "Real .pdf state unchanged; no default app was modified.",
    "Logs: $workspace"
) -join [Environment]::NewLine
[IO.File]::WriteAllText("$workspace/summary.txt", $summary, [Text.UTF8Encoding]::new($false))
Write-Host $summary
