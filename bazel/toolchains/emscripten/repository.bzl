"""Expose the already-installed emsdk to Bazel without fetching anything.

The SDK (about 2.7 GB with its LLVM and Node) is not declared file by file.
The repository holds the absolute paths of the SDK's parts (`paths.bzl`) and
copies of the install records of the emsdk and of the Python that runs it
(`install.json`, `python-install.json`): the pinned archive checksums and the
frozen system libraries (docs/dependencies.md). The toolchain's actions list
them as inputs, so a different SDK changes every action key. `path` and
`python` are below the dependency directory.

Every build resolves the registered toolchains, so a machine without the web
dependencies must still load this repository: it then holds empty paths and
the wasm toolchain fails when a wasm target needs it. An emsdk that is there
but differs from the pins fails here.
"""

load("//bazel/platforms:host_repository.bzl", "dependencies_root", "read_installation", "require_installation")

def _single_child(ctx, directory, file):
    """`file` in the one version directory below `directory` (emsdk installs `node/<version>`)."""
    names = [child.basename for child in ctx.path(directory).readdir()]
    if len(names) != 1:
        fail("Expected exactly one version below %s, found %s" % (directory, names))
    path = "%s/%s/%s" % (directory, names[0], file)
    if not ctx.path(path).exists:
        fail("The emsdk installation is missing " + path)
    return path

def _emscripten_repository(ctx):
    root = dependencies_root(ctx) + "/" + ctx.attr.path
    ctx.file("BUILD.bazel", """
package(default_visibility = ["//visibility:public"])
exports_files(["paths.bzl"])
filegroup(name = "stamp", srcs = glob(["install.json", "python-install.json", "emscripten_config"]))
""")
    stamp = read_installation(ctx, ctx.attr.path, "emsdk", ctx.attr.version, ctx.attr.archives, {"tag": ctx.attr.version, "release": ctx.attr.release})
    if stamp == None:
        ctx.file("paths.bzl", 'EMSDK_ROOT = ""\nEMSDK_PYTHON = ""\nEMSDK_NODE = ""\n')
        return
    for required in ["upstream/emscripten/emcc.py", "upstream/emscripten/em++.py", "upstream/emscripten/emar.py", ".emscripten"]:
        if not ctx.path(root + "/" + required).exists:
            fail("The configured emsdk installation is incomplete (missing %s): %s" % (required, root))
    if not json.decode(stamp).get("frozenLibs"):
        fail("The emsdk has no frozen system libraries (docs/dependencies.md): " + root)
    python_stamp = require_installation(ctx, ctx.attr.python, "python", ctx.attr.python_version, {ctx.attr.python_archive: ctx.attr.python_sha256})
    python = dependencies_root(ctx) + "/" + ctx.attr.python + "/python.exe"
    if not ctx.path(python).exists:
        fail("The pinned Python is missing " + python)
    ctx.file("install.json", stamp)
    ctx.file("python-install.json", python_stamp)
    ctx.file("emscripten_config", ctx.read(root + "/.emscripten"))
    ctx.file("paths.bzl", """EMSDK_ROOT = "%s"
EMSDK_PYTHON = "%s"
EMSDK_NODE = "%s"
""" % (root, python, _single_child(ctx, root + "/node", "node.exe")))

emscripten_repository = repository_rule(
    implementation = _emscripten_repository,
    attrs = {
        "path": attr.string(mandatory = True),
        "version": attr.string(mandatory = True),
        "release": attr.string(mandatory = True),
        # Archive name: SHA-256, as install.json records them.
        "archives": attr.string_dict(mandatory = True),
        "python": attr.string(mandatory = True),
        "python_version": attr.string(mandatory = True),
        "python_archive": attr.string(mandatory = True),
        "python_sha256": attr.string(mandatory = True),
    },
    local = True,
)
