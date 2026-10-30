# Dependencies

Everything the build, the tests and the setup scripts need lives in the dependency directory,
outside the repository and not versioned: `es2-dependencies` beside the main checkout, or the
folder `ES2_DEPENDENCIES` names. The folder may be shared with other projects, as long as it
holds the pinned versions below; es2 uses only the tools listed here. No system PATH, registry
or installed game file is changed. New dependencies need the owner's approval
([CLAUDE.md](../CLAUDE.md) §3). The game data (the CD image and the first
installation) lives in `es2-data` ([CD image](#cd-image)).

es2 downloads and installs no tool. Each tool's folder holds an `install.json` with the tool's
name, its version and the SHA-256 of every official release archive it was unpacked from. The
repository rules (pins in `MODULE.bazel`) and the setup scripts compare it with the pins and stop
with what is missing or differs. `tools/setup-dependencies.ps1` checks the Windows build's tools,
`-Platform` SDL3 alone and `-Web` the web build's (`setup-platform-dependencies.ps1`,
`setup-web-dependencies.ps1`); they only read, and a missing item names its pinned archive, the
official URL and the SHA-256.

| Dependency | Version | Folder | Pinned archive |
|---|---|---|---|
| Python | 3.14.2, python-build-standalone `install_only` | `python` | `cpython-3.14.2+20251209-x86_64-pc-windows-msvc-install_only.tar.gz` |
| LLVM-MinGW | 20261006, UCRT, Windows x64 host; Clang 23.1.3, x86 targets | `llvm-mingw` | `llvm-mingw-20261006-ucrt-x86_64.zip` |
| SDL3 | 3.4.20, official MinGW binaries for x86/x64 | `sdl3` | `SDL3-devel-3.4.20-mingw.zip` |
| emsdk | 7.0.1: Emscripten 7.0.1 and Node.js 24.19.0, run by the Python above | `emsdk` | `emsdk-7.0.1.tar.gz`, `9146b21a8350e85c9934cf570f7a6ceb7470623b-wasm-binaries.zip`, `node-v24.19.0-win-x64.zip` |
| FFmpeg | 9.0.2, gyan.dev full build | `ffmpeg` | `ffmpeg-9.0.2-full_build.zip` |
| Bazel | 9.3.0 | on PATH, or `ES2_BAZEL` | |
| PowerShell 7, 7-Zip, git | system installations | | |
| Bazel modules | `rules_cc`, `platforms`, `bazel_skylib`, `brotli` from the Bazel Central Registry | the repository cache | pinned in `MODULE.bazel` and `MODULE.bazel.lock` |

Disassembly is `llvm-objdump` of the pinned LLVM-MinGW. Bazel reads the tool paths from
`bazel/platforms/host_tools.bzl` (`HOST_PYTHON`, `HOST_PWSH`, `HOST_NODE`, `HOST_FFMPEG`),
which takes them from the `@es2_host` repository (`bazel/platforms/host_repository.bzl`).

## The tool folders

Each folder is made by hand from its pinned archive, then given its `install.json`:

```json
{ "name": "sdl3", "version": "3.4.20", "archives": { "SDL3-devel-3.4.20-mingw.zip": "<SHA-256>" } }
```

- `python`: the archive's `python` folder. `llvm-mingw`, `sdl3`, `ffmpeg`: the archive's one top
  folder. The names in `install.json` are the folder names.
- `emsdk`: the emsdk of the tag, with the release archive and Node's archive in its `downloads`;
  `emsdk install 7.0.1` and `emsdk activate 7.0.1` run with the pinned Python and
  `EMSDK_KEEP_DOWNLOADS=1`, so emsdk fetches nothing. `embuilder build` then builds the frozen
  system libraries of `setup-web-dependencies.ps1`. Its `install.json` also has `tag` (`7.0.1`),
  `release` (the release hash) and `frozenLibs` (that list).

## Local paths

The repository holds no machine paths. `es2-dependencies` and `es2-data` sit beside the main
checkout; `ES2_DEPENDENCIES` and `ES2_DATA_REPO` override them, `ES2_PWSH` the PowerShell 7
otherwise found on PATH. The scripts find the main checkout through git (also from a worktree;
`Get-Es2Layout` in `tools/reference-game/setup/CloneGuard.psm1`). Bazel gets the paths from the
git-ignored `local.bazelrc`, which `.bazelrc` imports and `tools/write-local-bazelrc.ps1`
writes: the output user root, repository cache and disk cache (default the main checkout's
`build/bazel`; `-OutputRoot`, `-RepositoryCache` and `-DiskCache` put them elsewhere, for example
into a shared dependency directory, and `-NoDownload` adds `--repository_disable_download`),
`ES2_DEPENDENCIES`, `ES2_PWSH`, the compiler PATH, and `ES2_DATA_ROOT` / `ES2_DATA_REPO` (not with
`-NoData`). `tools/worker.ps1` copies it into a new worktree; another worktree or clone runs
the script or copies the file. The longest path Bazel writes below the output base
(`<output user root>/<hash>`) has about 160 characters (a sharded test's log); an output user
root of at most 60 characters keeps every path below Windows' limit of 260.

## CD image

The game data comes only from the user's copy of the reference image
`EarthSiege2_Freeware_GoldGames_1r11_withAudio.iso`
([reference_version.md](reference_version.md)), kept unmodified in `game/` of `es2-data`
together with `game/native-r111`, the first portable installation
([setup.md](reference-game/setup.md#prepare-the-original-media)); `es2-data` stores both with
Git LFS. `tools/reference-game/setup/extract_data_track.py` writes the image's data track to
`build/extracted/earthsiege2-data.iso`, 7-Zip extracts the files to `build/extracted/cd`
(`ES2_DATA_ROOT`), and the web build cuts the CD music from the raw image. The hash lists in
`data/` identify every file; nothing from the CD is committed to this repository, and what the
tools make from the image (the data track, the extracted CD, the cloned installations) stays in
the ignored `build/`.

## Bazel

The Bazel of `.bazelversion` comes from PATH (or `ES2_BAZEL`); `Es2Bazel.psm1` and
`check_mutations.ps1` refuse another version. `.bazelrc` enforces the lock file
(regenerate with `bazel mod deps --lockfile_mode=update` after a Bazel or module update). Only
the repositories the requested targets need are fetched; never run `bazel vendor` or
`bazel fetch` without target patterns. Build set-up: [build_system.md](build_system.md).

**Caching trap:** `no-cache` and `local` keep a test out of the disk cache, but the output
base's action cache still records it: a second run in the same output base shows `(cached)`.
It reruns only in a fresh output base or after a dependency changes.

## Web build

`tools/setup-web-dependencies.ps1` (also `setup-dependencies.ps1 -Web`) checks the emsdk's and
FFmpeg's install records and links test programs against the frozen cache. The Windows build does
not need either.

- **Frozen cache.** The system libraries are built once into the emsdk's cache; with
  `EM_FROZEN_CACHE=1` (set by the Bazel wrappers) emcc writes nothing under `emsdk` and needs no
  network. emcc needs `EM_CONFIG`, `EMSDK_PYTHON` and `EMSDK_NODE`.
- **Traps of emcc 7.0.1.** `-sSTACK_FIRST` is an error on the command line;
  `-sGLOBAL_BASE` takes a decimal number (`8388608`, not `0x800000`).
- **FFmpeg** must have libdav1d among the decoders and libopus and libsvtav1 or libaom-av1
  among the encoders.

## Real-data test inputs

Tests read the extracted CD at `ES2_DATA_ROOT` and the `es2-data` checkout at
`ES2_DATA_REPO`; `local.bazelrc` sets both as `--test_env` and `--repo_env` (keep them equal).
The repository rules in `tools/reference-game/data_inputs.bzl` put their content digests into
the action keys:

- `@es2_data//:reference_binaries`: the executables and DLLs of `data/reference_hashes.txt`,
  each checked against its hash; used by the in-vitro tests and the proxy reference tests.
- `@es2_data//:cd`: the above plus a digest over every CD file; the other real-data tests.
- `@es2_recorded//:outputs`: digests of `oracle/golden` and `oracle/launch` in `es2-data`.

Without data the groups hold only `status.txt` and the tests skip; a pinned binary with
another hash fails the fetch. Tests that also read untracked inputs under `es2-data` are
tagged `no-cache`.

## Fresh-clone check

`tools/check-fresh-clone.ps1` clones the local repository into a temporary directory, gives it a
`local.bazelrc` without data (with the caches of the source's `local.bazelrc`), runs
`setup-dependencies.ps1 -VerifyOnly` and `bazel test //... --keep_going` with
`ES2_DATA_ROOT` emptied in its own output base, and writes a report. A fresh machine needs
Windows x64 with git, PowerShell 7, Bazel, `ddraw.dll` in `SysWOW64` and the dependency directory
with `python`, `llvm-mingw` and `sdl3`; the first build needs network for the Bazel modules
unless the repository cache holds them. Without CD data the real-data tests skip.

## REA MCP server

[REA](https://github.com/morluto/rea) is an MCP server for static analysis with Ghidra as its
backend, used as an analysis aid only ([CLAUDE.md](../CLAUDE.md) §3). It is not part of
the dependency directory and not a build or test input; `llvm-objdump` listings stay canonical. It
opens the CD's executables as x86 PE (not DLLs); its pseudocode drops call arguments and
registers, so the listing stays the source for register contracts.
