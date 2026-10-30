# Checks the dependency directory (docs/dependencies.md) against the pins below. It reads and hashes only: it never
# downloads, extracts, copies or writes anything.
#
#   & tools\setup-dependencies.ps1             # Bazel, PowerShell 7, Python, LLVM-MinGW, ddraw.dll and SDL3
#   & tools\setup-dependencies.ps1 -Platform   # SDL3 only (setup-platform-dependencies.ps1)
#   & tools\setup-dependencies.ps1 -Web        # emsdk and FFmpeg (setup-web-dependencies.ps1)
#
# One line per item, "[OK|MISSING|MISMATCH|WARN] item - detail"; exit status 1 if an item the build needs is MISSING
# or MISMATCH. A MISSING line names the pinned archive, its official URL and SHA-256.
[CmdletBinding()]
param(
    # Default: ES2_DEPENDENCIES, else es2-dependencies beside the main checkout (Get-Es2Layout).
    [string]$Destination = '',
    [switch]$Platform,
    [switch]$Web,
    # Accepted for older callers; the scripts only verify.
    [switch]$VerifyOnly
)
$ErrorActionPreference = 'Stop'
if (!$Destination) {
    Import-Module (Join-Path $PSScriptRoot 'reference-game\setup\CloneGuard.psm1')
    $Destination = (Get-Es2Layout).Dependencies
}
if ($Platform) {
    & (Join-Path $PSScriptRoot 'setup-platform-dependencies.ps1') -Destination $Destination
    exit $LASTEXITCODE
}
if ($Web) {
    & (Join-Path $PSScriptRoot 'setup-web-dependencies.ps1') -Destination $Destination
    exit $LASTEXITCODE
}
$Destination = [IO.Path]::GetFullPath($Destination)
Import-Module (Join-Path $PSScriptRoot 'Es2Dependencies.psm1') -Force
Reset-Es2Verdicts

# The pins (also in MODULE.bazel, which the repository rules check). Python: python-build-standalone, install_only.
$pin = @{ version='3.14.2'; directory='python'; archive='cpython-3.14.2+20251209-x86_64-pc-windows-msvc-install_only.tar.gz'
    url='https://github.com/astral-sh/python-build-standalone/releases/download/20251209/cpython-3.14.2+20251209-x86_64-pc-windows-msvc-install_only.tar.gz'
    sha256='0d660bba9f58cb552e7e99e1f96a9c67b41618c9b8d29f9f3515fe2b5ad1966e' }
$packages = @(
    @{ directory='llvm-mingw'; name='llvm-mingw'; version='20261006'; archive='llvm-mingw-20261006-ucrt-x86_64.zip'
       url='https://github.com/mstorsjo/llvm-mingw/releases/download/20261006/llvm-mingw-20261006-ucrt-x86_64.zip'
       sha256='317492c456aa27ee607a5919f1d2d38dcdc1112516a24d0bf4b00d078f52d17a'; clang='23.1.3' }
)
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))

# Bazel (PATH or ES2_BAZEL) against .bazelversion.
$expected = (Get-Content -LiteralPath (Join-Path $repoRoot '.bazelversion') -TotalCount 1).Trim()
$bazel = if ($env:ES2_BAZEL) { $env:ES2_BAZEL } else { Get-Command bazel -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source }
if (!$bazel) { Write-Es2Verdict MISSING 'Bazel' "no bazel on PATH and ES2_BAZEL unset; .bazelversion requires $expected" }
elseif (!(Test-Path -LiteralPath $bazel)) { Write-Es2Verdict MISSING 'Bazel' "ES2_BAZEL $bazel does not exist" }
else {
    $actual = (& $bazel --version 2>$null | Select-Object -First 1)
    if ($actual -eq "bazel $expected") { Write-Es2Verdict OK 'Bazel' "$expected at $bazel" }
    else { Write-Es2Verdict MISMATCH 'Bazel' "$bazel reports '$actual'; .bazelversion requires $expected" }
}
# PowerShell 7 of Bazel's actions (bazel/platforms/host_repository.bzl): ES2_PWSH, else pwsh.exe on PATH.
$pwshPath = if ($env:ES2_PWSH) { $env:ES2_PWSH } else { Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source }
if (!$pwshPath) { Write-Es2Verdict MISSING 'PowerShell 7' 'no pwsh.exe on PATH and ES2_PWSH unset' }
elseif (Test-Path -LiteralPath $pwshPath) { Write-Es2Verdict OK 'PowerShell 7' $pwshPath }
else { Write-Es2Verdict MISSING 'PowerShell 7' "ES2_PWSH $pwshPath does not exist" }

# Python: its install record and the version it reports.
$pythonDirectory = Join-Path $Destination $pin.directory
$check = Test-Es2InstallRecord -Folder $pythonDirectory -Name 'python' -Version $pin.version -Archives @{ $pin.archive = $pin.sha256 }
$pythonExe = Join-Path $pythonDirectory 'python.exe'
if ($check.Status -eq 'MISSING') { Write-Es2Verdict MISSING "Python $($pin.version)" "$($check.Detail); unpack the $(Format-Es2Pin $pin) there" }
elseif ($check.Status -ne 'OK') { Write-Es2Verdict MISMATCH "Python $($pin.version)" $check.Detail }
elseif (!(Test-Path -LiteralPath $pythonExe)) { Write-Es2Verdict MISSING "Python $($pin.version)" "$pythonExe absent" }
else {
    $version = (& $pythonExe -I -c 'import sys; print(sys.version.split()[0])' 2>&1 | Select-Object -First 1)
    if ($version -eq $pin.version) { Write-Es2Verdict OK "Python $($pin.version)" "$pythonExe; $($check.Detail)" }
    else { Write-Es2Verdict MISMATCH "Python $($pin.version)" "$pythonExe reports '$version'" }
}

# LLVM-MinGW: its install record and the Clang it reports.
foreach ($package in $packages) {
    $target = Join-Path $Destination $package.directory
    $check = Test-Es2InstallRecord -Folder $target -Name $package.name -Version $package.version -Archives @{ $package.archive = $package.sha256 }
    $clang = Join-Path $target 'bin\clang.exe'
    if ($check.Status -eq 'MISSING') { Write-Es2Verdict MISSING $package.directory "$($check.Detail); unpack the $(Format-Es2Pin $package) there" }
    elseif ($check.Status -ne 'OK') { Write-Es2Verdict MISMATCH $package.directory $check.Detail }
    elseif (!(Test-Path -LiteralPath $clang)) { Write-Es2Verdict MISSING $package.directory "$clang absent" }
    else {
        $version = (& $clang --version 2>$null | Select-Object -First 1)
        if ($version -match "clang version $([regex]::Escape($package.clang)) ") { Write-Es2Verdict OK $package.directory "$($package.version), Clang $($package.clang); $($check.Detail)" }
        else { Write-Es2Verdict MISMATCH $package.directory "clang reports '$version'; the pin is Clang $($package.clang)" }
    }
}

# System DirectDraw library read by the proxy build (proxy_host_inputs).
$module = Get-Content -LiteralPath (Join-Path $repoRoot 'MODULE.bazel') -Raw
if ($module -match '(?m)^\s*ddraw\s*=\s*"([^"]+)"') {
    if (Test-Path -LiteralPath $Matches[1]) { Write-Es2Verdict OK 'ddraw.dll' $Matches[1] } else { Write-Es2Verdict MISSING 'ddraw.dll' "$($Matches[1]) (MODULE.bazel proxy_host)" }
}
$problems = Get-Es2VerdictProblems

# SDL3 (its pin is in setup-platform-dependencies.ps1).
$platformOutput = @(& (Join-Path $PSScriptRoot 'setup-platform-dependencies.ps1') -Destination $Destination)
$platformOutput | ForEach-Object { Write-Output $_ }
$problems += @($platformOutput | Where-Object { $_ -match '^\[(MISSING|MISMATCH)\]' }).Count
if ($problems) { Write-Output "$problems item(s) missing or mismatched."; exit 1 }
Write-Output 'All required dependencies verified.'
exit 0
