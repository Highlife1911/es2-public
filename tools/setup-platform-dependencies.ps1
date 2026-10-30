# Checks the SDL3 of the dependency directory (docs/dependencies.md) against the pin below: its install.json and the
# headers, import libraries and DLLs of both targets. Reads only; never downloads, extracts or writes.
# One line per item, "[OK|MISSING|MISMATCH] item - detail" (as setup-dependencies.ps1); exit status 1 on a problem.
[CmdletBinding()]
param(
    [string]$Destination = '',
    # Accepted for older callers; the script only verifies.
    [switch]$VerifyOnly
)
$ErrorActionPreference = 'Stop'
if (!$Destination) {
    Import-Module (Join-Path $PSScriptRoot 'reference-game\setup\CloneGuard.psm1')
    $Destination = (Get-Es2Layout).Dependencies
}
$Destination = [IO.Path]::GetFullPath($Destination)
Import-Module (Join-Path $PSScriptRoot 'Es2Dependencies.psm1') -Force
Reset-Es2Verdicts

# The pin (also in MODULE.bazel). The hash is the official release asset's:
# https://github.com/libsdl-org/SDL/releases/expanded_assets/release-3.4.20
$packages = @(
    @{
        directory='sdl3'; name='sdl3'; version='3.4.20'; archive='SDL3-devel-3.4.20-mingw.zip'
        url='https://github.com/libsdl-org/SDL/releases/download/release-3.4.20/SDL3-devel-3.4.20-mingw.zip'
        sha256='5d321d3d2d499cfabad3023921e4b56bbec03558060f4e195ce626d200126442'
    }
)
foreach ($package in $packages) {
    $target = Join-Path $Destination $package.directory
    $check = Test-Es2InstallRecord -Folder $target -Name $package.name -Version $package.version -Archives @{ $package.archive = $package.sha256 }
    if ($check.Status -eq 'MISSING') { Write-Es2Verdict MISSING "SDL3 $($package.version)" "$($check.Detail); unpack the $(Format-Es2Pin $package) there"; continue }
    if ($check.Status -ne 'OK') { Write-Es2Verdict MISMATCH "SDL3 $($package.version)" $check.Detail; continue }
    $absent = @(foreach ($arch in 'i686', 'x86_64') {
        foreach ($file in 'include\SDL3\SDL.h', 'lib\libSDL3.dll.a', 'bin\SDL3.dll') {
            $path = Join-Path $target "$arch-w64-mingw32\$file"
            if (!(Test-Path -LiteralPath $path)) { $path }
        }
    })
    if ($absent) { Write-Es2Verdict MISSING "SDL3 $($package.version)" "incomplete: $($absent -join ', ') absent" }
    else { Write-Es2Verdict OK "SDL3 $($package.version)" $check.Detail }
}
if (Get-Es2VerdictProblems) { exit 1 }
