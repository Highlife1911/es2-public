"""The machine's dependency directory and host tools as a repository (@es2_host).

The pinned tools live in the dependency directory of docs/dependencies.md:
`--repo_env=ES2_DEPENDENCIES` (written to local.bazelrc by
tools/write-local-bazelrc.ps1), else `es2-dependencies` beside the checkout.
Each tool's folder holds an `install.json` with its name, version and the
SHA-256 of the archive it came from; the repository rules check it against
the pins in MODULE.bazel and fail with what is missing. Nothing is fetched.
"""

def dependencies_root(ctx):
    """The dependency directory as an absolute path with forward slashes."""
    root = ctx.getenv("ES2_DEPENDENCIES", "").strip()
    if not root:
        root = str(ctx.workspace_root.dirname) + "/es2-dependencies"
    return root.replace("\\", "/").rstrip("/")

def read_installation(ctx, directory, name, version, archives, extra = {}):
    """The text of `<dependency directory>/<directory>/install.json`, checked against the pins.

    Fails unless it names `name` at `version`, records each archive of `archives`
    (archive name: SHA-256) with that hash and has each `extra` field. Returns
    None when the folder has no install.json.
    """
    folder = dependencies_root(ctx) + "/" + directory
    stamp = ctx.path(folder + "/install.json")
    if not stamp.exists:
        return None
    text = ctx.read(stamp)
    record = json.decode(text)
    problems = []
    if record.get("name") != name or record.get("version") != version:
        problems.append("it names %s %s" % (record.get("name"), record.get("version")))
    recorded = record.get("archives") or {}
    for archive, sha256 in archives.items():
        if recorded.get(archive) != sha256:
            problems.append("archive %s has %s, the pin is %s" % (archive, recorded.get(archive, "no entry"), sha256))
    for field, value in extra.items():
        if record.get(field) != value:
            problems.append("%s is %s, the pin is %s" % (field, record.get(field), value))
    if problems:
        fail("%s/install.json does not hold the pinned %s %s (docs/dependencies.md): %s" % (folder, name, version, "; ".join(problems)))
    return text

def require_installation(ctx, directory, name, version, archives, extra = {}):
    """As read_installation, but a folder without install.json fails too."""
    text = read_installation(ctx, directory, name, version, archives, extra)
    if text == None:
        fail("The pinned %s %s is missing: no %s/%s/install.json (docs/dependencies.md)" % (name, version, dependencies_root(ctx), directory))
    return text

def _es2_host_impl(ctx):
    pwsh = ctx.getenv("ES2_PWSH", "").strip() or ctx.which("pwsh.exe") or "pwsh.exe"
    require_installation(ctx, "python", "python", ctx.attr.python_version, {ctx.attr.python_archive: ctx.attr.python_sha256})

    # FFmpeg is a web dependency: checked when it is there; the targets that run it fail without it.
    read_installation(ctx, "ffmpeg", "ffmpeg", ctx.attr.ffmpeg_version, {ctx.attr.ffmpeg_archive: ctx.attr.ffmpeg_sha256})
    ctx.file("BUILD.bazel", 'exports_files(["paths.bzl"])\n')
    ctx.file("paths.bzl", 'DEPENDENCIES = "%s"\nPWSH = "%s"\n' % (dependencies_root(ctx), str(pwsh).replace("\\", "/")))

es2_host = repository_rule(
    implementation = _es2_host_impl,
    attrs = {
        "python_version": attr.string(mandatory = True),
        "python_archive": attr.string(mandatory = True),
        "python_sha256": attr.string(mandatory = True),
        "ffmpeg_version": attr.string(mandatory = True),
        "ffmpeg_archive": attr.string(mandatory = True),
        "ffmpeg_sha256": attr.string(mandatory = True),
    },
    local = True,
)
