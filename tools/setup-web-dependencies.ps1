# Checks the web dependencies of the dependency directory (docs/dependencies.md) against the pins below: the emsdk
# with its frozen system libraries, and FFmpeg. Reads only: it never downloads, extracts or writes in the dependency
# directory (the link test of the frozen cache builds in a scratch directory under TEMP and removes it).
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
$emsdkDir = Join-Path $Destination 'emsdk'
$ffmpegDir = Join-Path $Destination 'ffmpeg'
# The emsdk runs on the pinned Python of setup-dependencies.ps1.
$pythonExe = Join-Path $Destination 'python\python.exe'

# The pins (also in MODULE.bazel, which the repository rules check). The emsdk folder is the emsdk of the tag, with
# the SDK of the release and its Node installed from the two archives below, and the frozen libraries built.
$emsdkTag = '7.0.1'
$releasesHash = '9146b21a8350e85c9934cf570f7a6ceb7470623b'   # emscripten-releases-tags.json, "7.0.1"
$releases = 'https://storage.googleapis.com/webassembly/emscripten-releases-builds'
$archives = @(
    @{ name="emsdk-$emsdkTag.tar.gz"; url="https://github.com/emscripten-core/emsdk/archive/refs/tags/$emsdkTag.tar.gz"
       sha256='bfd13deac54e4cbefac37aec0277a24f46c33823c17004d99caa62b37f122bf3' }
    @{ name="$releasesHash-wasm-binaries.zip"; url="$releases/win/$releasesHash/wasm-binaries.zip"
       sha256='5a8913d76bd0f36ca575864236fc5049cd25a7cbe5d4d730b9814f50f8755a81' }
    @{ name='node-v24.19.0-win-x64.zip'; url='https://nodejs.org/dist/v24.19.0/node-v24.19.0-win-x64.zip'
       sha256='57f71ab3652e797d84acddc79c81cc9ff1c6ddb2a1974cdb83f00fee9bff4c73' }   # also the emsdk's deps/ copy
)
$nodeExe = Join-Path $emsdkDir 'node\24.19.0_64bit\node.exe'
$ffmpegArchive = @{ name='ffmpeg'; version='9.0.2'; archive='ffmpeg-9.0.2-full_build.zip'
    url='https://github.com/GyanD/codexffmpeg/releases/download/9.0.2/ffmpeg-9.0.2-full_build.zip'
    sha256='759d0a9831c436a0eb331ad36f236c06cb04aaa0005da46571f0e9d3d9206f6b' }   # also the GitHub release asset digest
$ffmpegVersionPattern = '^ffmpeg version 9\.0\.2-full_build-www\.gyan\.dev '
$emccVersionPattern = '\) 7\.0\.1 \('
# System libraries the web build links (docs/web_build.md section 14: -sFILESYSTEM=0, no pthreads, no ASYNCIFY),
# built into emsdk\upstream\emscripten\cache by `embuilder build` and recorded as frozenLibs in install.json.
# EM_FROZEN_CACHE=1 makes every build use only the cache, with no cache write and no network.
$frozenLibs = @('crt1', 'libc', 'libc-debug', 'libc++', 'libc++-debug', 'libc++-noexcept', 'libc++abi', 'libc++abi-debug', 'libc++abi-noexcept',
    'libunwind', 'libclang_rt.builtins', 'libdlmalloc', 'libdlmalloc-debug', 'libGL-getprocaddr', 'libal', 'libhtml5', 'libsockets',
    'libstubs', 'libstubs-debug', 'libnoexit')
# The link options of web_build.md section 14 as emcc 7.0.1 takes them: -sSTACK_FIRST is an internal setting (the SDK
# links with --no-stack-first already) and -sGLOBAL_BASE takes a decimal number.
$smokeLinkFlags = @('-sMODULARIZE', '-sEXPORT_ES6', '-sENVIRONMENT=worker,node', '-sINITIAL_MEMORY=64MB', '-sALLOW_MEMORY_GROWTH',
    '-sMAXIMUM_MEMORY=2GB', '-sSTACK_SIZE=16MB', '-sGLOBAL_BASE=8388608')
# source, compiler, extra flags; the cases reach the release, debug (-O0), exit-less and Node-filesystem variants of the libraries.
$smokeCases = @(
    @('smoke.c', 'emcc', '-O2', '-sFILESYSTEM=0', '-sEXIT_RUNTIME'),
    @('smoke.c', 'emcc', '-O0', '-sFILESYSTEM=0', '-sEXIT_RUNTIME'),
    @('smoke.c', 'emcc', '-O3', '-g', '-sFILESYSTEM=0'),
    @('smoke.c', 'emcc', '-O2', '-sNODERAWFS', '-sEXIT_RUNTIME'),
    @('smoke.cpp', 'em++', '-O2', '-sFILESYSTEM=0', '-sEXIT_RUNTIME'),
    @('smoke.cpp', 'em++', '-O0', '-fno-exceptions', '-sFILESYSTEM=0')
)

# Environment of the emsdk as the Bazel wrappers set it; restored after the call.
function Invoke-WithEmscriptenEnvironment([scriptblock]$Body) {
    $set = @{
        EM_CONFIG = Join-Path $emsdkDir '.emscripten'
        EMSDK_PYTHON = $pythonExe
        EMSDK_NODE = $nodeExe
        EM_FROZEN_CACHE = '1'
        EMSDK = $emsdkDir
        PATH = (Join-Path $emsdkDir 'upstream\emscripten') + ';' + (Join-Path $emsdkDir 'upstream\bin') + ';' + $env:PATH
    }
    $saved = @{}
    foreach ($key in $set.Keys) { $saved[$key] = [Environment]::GetEnvironmentVariable($key); [Environment]::SetEnvironmentVariable($key, $set[$key]) }
    try { & $Body } finally { foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) } }
}

# Builds, in a scratch directory outside the dependency tree, a C and a C++ program with the web link options
# against the frozen cache and runs the first one under the emsdk Node. Returns '' or the failure.
function Test-FrozenCache {
    $scratch = Join-Path ([IO.Path]::GetTempPath()) ('es2-emcc-smoke-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $scratch | Out-Null
    try {
        [IO.File]::WriteAllText((Join-Path $scratch 'smoke.c'), "#include <stdio.h>`n#include <stdlib.h>`n#include <string.h>`n#include <math.h>`nint main(int c, char** v) { char* p = malloc(64); strcpy(p, `"ok`"); printf(`"%s %f\n`", p, sqrt((double)c)); free(p); return 0; }`n")
        [IO.File]::WriteAllText((Join-Path $scratch 'smoke.cpp'), "#include <string>`n#include <vector>`nint main(int c, char**) { std::vector<std::string> v(c, `"ok`"); return (int)v.size() - c; }`n")
        return Invoke-WithEmscriptenEnvironment {
            $index = 0
            foreach ($case in $smokeCases) {
                $index++
                $tool = Join-Path $emsdkDir "upstream\emscripten\$($case[1]).exe"
                $log = & $tool (Join-Path $scratch $case[0]) -o (Join-Path $scratch "smoke$index.mjs") @($case[2..($case.Count - 1)]) @smokeLinkFlags 2>&1
                if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath (Join-Path $scratch "smoke$index.wasm"))) { return "$($case -join ' ') failed: $($log -join ' ')" }
            }
            $module = [Uri]::new((Join-Path $scratch 'smoke1.mjs')).AbsoluteUri
            $out = & $nodeExe --input-type=module -e "import m from '$module'; await m();" 2>&1
            if ($LASTEXITCODE -ne 0 -or ($out -join ' ') -notmatch '^ok ') { return "smoke program failed under Node: $($out -join ' ')" }
            return ''
        }
    } finally { Remove-Item -LiteralPath $scratch -Recurse -Force -ErrorAction SilentlyContinue }
}

function Test-Emsdk {
    $pins = @{}
    foreach ($archive in $archives) { $pins[$archive.name] = $archive.sha256 }
    $check = Test-Es2InstallRecord -Folder $emsdkDir -Name 'emsdk' -Version $emsdkTag -Archives $pins -Extra @{ tag = $emsdkTag; release = $releasesHash }
    if ($check.Status -eq 'MISSING') {
        Write-Es2Verdict MISSING "emsdk $emsdkTag" "$($check.Detail); install it from the pinned archives: $(($archives | ForEach-Object { "$($_.name) ($($_.url), SHA-256 $($_.sha256))" }) -join ', ')"
        return
    }
    if ($check.Status -ne 'OK') { Write-Es2Verdict MISMATCH "emsdk $emsdkTag" $check.Detail; return }
    $absent = @(foreach ($path in (Join-Path $emsdkDir '.emscripten'), (Join-Path $emsdkDir 'upstream\emscripten\emcc.exe'), $nodeExe, $pythonExe) {
        if (!(Test-Path -LiteralPath $path)) { $path }
    })
    if ($absent) { Write-Es2Verdict MISSING "emsdk $emsdkTag" "incomplete: $($absent -join ', ') absent"; return }
    $version = Invoke-WithEmscriptenEnvironment { (& (Join-Path $emsdkDir 'upstream\emscripten\emcc.exe') --version 2>&1 | Select-Object -First 1) }
    if ($version -match $emccVersionPattern) { Write-Es2Verdict OK "emsdk $emsdkTag" "emcc: $version; $($check.Detail)" }
    else { Write-Es2Verdict MISMATCH "emsdk $emsdkTag" "emcc reports '$version'; the pin is Emscripten $emsdkTag"; return }

    $libsBuilt = @($check.Record.frozenLibs)
    if (($libsBuilt -join ',') -ne ($frozenLibs -join ',')) {
        Write-Es2Verdict MISSING 'emsdk cache' "frozenLibs '$($libsBuilt -join ' ')' in install.json differ from the pinned list '$($frozenLibs -join ' ')' (embuilder build <list>)"
        return
    }
    $failure = Test-FrozenCache
    if ($failure) { Write-Es2Verdict MISMATCH 'emsdk cache' $failure }
    else { Write-Es2Verdict OK 'emsdk cache' "frozen ($($frozenLibs -join ' ')); C and C++ link with the web options offline" }
}

function Test-Ffmpeg {
    $check = Test-Es2InstallRecord -Folder $ffmpegDir -Name $ffmpegArchive.name -Version $ffmpegArchive.version -Archives @{ $ffmpegArchive.archive = $ffmpegArchive.sha256 }
    if ($check.Status -eq 'MISSING') { Write-Es2Verdict MISSING "FFmpeg $($ffmpegArchive.version)" "$($check.Detail); unpack the $(Format-Es2Pin $ffmpegArchive) there"; return }
    if ($check.Status -ne 'OK') { Write-Es2Verdict MISMATCH "FFmpeg $($ffmpegArchive.version)" $check.Detail; return }
    $exe = Join-Path $ffmpegDir 'bin\ffmpeg.exe'
    if (!(Test-Path -LiteralPath $exe)) { Write-Es2Verdict MISSING "FFmpeg $($ffmpegArchive.version)" "$exe absent"; return }
    $version = (& $exe -hide_banner -version 2>&1 | Select-Object -First 1)
    if ($version -notmatch $ffmpegVersionPattern) { Write-Es2Verdict MISMATCH "FFmpeg $($ffmpegArchive.version)" "ffmpeg reports '$version'"; return }
    $decoders = (& $exe -hide_banner -decoders 2>&1) -join "`n"
    $encoders = (& $exe -hide_banner -encoders 2>&1) -join "`n"
    $missing = @()
    if ($decoders -notmatch '\blibdav1d\b') { $missing += 'libdav1d (decoder)' }
    if ($encoders -notmatch '\blibsvtav1\b' -and $encoders -notmatch '\blibaom-av1\b') { $missing += 'libsvtav1 or libaom-av1 (encoder)' }
    if ($encoders -notmatch '\blibopus\b') { $missing += 'libopus (encoder)' }
    if ($missing) { Write-Es2Verdict MISMATCH "FFmpeg $($ffmpegArchive.version)" "build lacks $($missing -join ', ')" }
    else { Write-Es2Verdict OK "FFmpeg $($ffmpegArchive.version)" "$version; libdav1d, libsvtav1/libaom-av1 and libopus present; $($check.Detail)" }
}

Test-Emsdk
Test-Ffmpeg
$problems = Get-Es2VerdictProblems
if ($problems) { Write-Output "$problems item(s) missing or mismatched."; exit 1 }
Write-Output 'All web dependencies verified.'
