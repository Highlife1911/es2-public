# window-lint: allow-file inherits console: runs as a Bazel test, whose windowless console the children share
"""build_site.py on the synthetic CD of testdata/site/cd_tree.json.

usage: test_build_site.py <build_site.py> <brotli_pack.exe> <cd_tree.json>

Checks the exclusions, the two trees and the language entries, the VOL split (member parts and
one rest part covering the file exactly), gamefiles.br (one stream decoded by brotli_pack, its
content the parts one after the other in the order of the files by extension and path, each part
at its offset against its hash and its file ranges, sizes and hashes in the manifest), deduplication, media entries without bytes, the copied media, CD music and
root files with the absent list, the self-test page only with --selftest, the build for a host page
(--embed: the code at the root, the raw content, manifest, media and CD music in data/), an equal
tree hash for two builds, the size limits, and that --out is never cleared unless it holds an
earlier site.
"""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

SCRIPT, BROTLI_PACK, TREE = (Path(a).resolve() for a in sys.argv[1:4])
spec = importlib.util.spec_from_file_location("build_site", SCRIPT)
site = importlib.util.module_from_spec(spec)
spec.loader.exec_module(site)
checks = 0


def check(value, detail=""):
    global checks
    checks += 1
    if not value:
        raise AssertionError(detail)


def raises(fn, text):
    try:
        fn()
    except site.BuildError as e:
        check(text in str(e), f"expected '{text}', got '{e}'")
        return
    check(False, f"no BuildError ('{text}')")


def noise(n, seed):
    state, out = seed & 0x7FFFFFFF, bytearray()
    for _ in range(n):
        state = (state * 1103515245 + 12345) & 0x7FFFFFFF
        out.append((state >> 13) & 0xFF)
    return bytes(out)


def vol_archive(members, content):
    """A VOLN archive (docs/formats/vol.md) of [directory, name, content spec] members."""
    directories = sorted({d for d, _, _ in members}, key=str.upper)
    strings = b"".join(d.encode("ascii") + b"\0" for d in directories)
    head = 18 + len(strings) + 18 * len(members)
    records, blocks, at = [], [], head
    for directory, name, spec in members:
        payload = content(spec, name)
        records.append(name.encode("ascii").ljust(13, b"\0") + bytes([directories.index(directory)]) + struct.pack("<I", at))
        blocks.append(b"\2" + struct.pack("<I", len(payload)) + b"meta" + payload + payload[-1:])
        at += len(payload) + 10
    return (b"VOLN\1\0\0\0\5" + bytes([len(directories)]) + struct.pack("<H", len(strings)) + strings
            + struct.pack("<HI", len(members), 18 * len(members)) + b"".join(records) + b"".join(blocks))


def write_cd(root, tree):
    files = tree["files"]
    made = {}

    def content(spec, name):
        if "text" in spec:
            return spec["text"].encode("latin-1")
        if "noise" in spec:
            return noise(spec["noise"], int(hashlib.sha256(name.encode()).hexdigest()[:8], 16))
        if "copy" in spec:
            return made.get(spec["copy"]) or content(files[spec["copy"]], spec["copy"])
        return vol_archive(spec["vol"], content)

    for name, spec in files.items():
        data = content(spec, name)
        made[name] = data
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
    return made


def decode(stream, work):
    source, out = work / "stream.br", work / "decoded.bin"
    source.write_bytes(stream)
    subprocess.run([str(BROTLI_PACK), "-d", str(source), str(out)], check=True)
    return out.read_bytes()


tree = json.loads(TREE.read_text(encoding="utf-8"))
with tempfile.TemporaryDirectory(dir=os.environ.get("TEST_TMPDIR")) as tmp:
    tmp = Path(tmp)
    cd = tmp / "cd"
    made = write_cd(cd, tree)
    media = tmp / "media"
    for name, body in (("c1.webm", b"v"), ("c1.audio.webm", b"a"), ("avf/intr_pt1.audio.webm", b"f"),
                       ("manifest.json", b"{}"), ("report.txt", b"x")):
        (media / name).parent.mkdir(parents=True, exist_ok=True)
        (media / name).write_bytes(body)
    audio = tmp / "audio"
    audio.mkdir()
    for name in site.CD_AUDIO_FILES:
        (audio / name).write_bytes(name.encode())
    root_files = [tmp / "vfs.js", tmp / "vfs.wasm"]
    for f in root_files:
        f.write_bytes(f.name.encode())

    out = tmp / "site"
    report = site.build(cd, out, BROTLI_PACK, media, audio, root_files)
    manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
    files = {f["path"]: f for f in manifest["files"]}

    # The trees.
    check(report["excluded"] == tree["excluded"], f"excluded: {report['excluded']}")
    expected_d = {"D:\\" + n.replace("/", "\\") for n in made
                  if not any(n == e or n.startswith(e + "/") for e in tree["excluded"])}
    expected_c = {"C:\\ES2\\" + n.replace("/", "\\") for n in made if n.split("/")[0] in site.INSTALL_DIRS}
    check(set(files) == expected_d | expected_c, f"paths: {sorted(set(files) ^ (expected_d | expected_c))}")
    check(all(files[p]["size"] == len(made[p[3:].replace("\\", "/")]) for p in expected_d), "D:\\ sizes")
    check("C:\\ES2\\ERROR.STR" not in files and not any("GERMAN" in p for p in expected_c), "no language files in C:\\ES2")
    check({"C:\\ES2", "C:\\ES2\\VOL", "D:\\", "D:\\GERMAN\\BILLBRD"} <= set(manifest["directories"]), "directories")
    check(not any(d.upper().startswith(("D:\\DEMOS", "D:\\AUTORUN")) for d in manifest["directories"]), "excluded directories")

    # Media entries.
    for p in ("D:\\AVI\\C1.AVI", "D:\\AVF\\INTR_PT1.AVI", "D:\\AVG\\INTR_PT1.AVI"):
        check(files[p]["flags"] == ["media", "no-bytes"] and files[p]["parts"] == [] and files[p]["size"] > 0, p)
    check(report["media_entries"] == 3, "media count")

    # The content holds every part at its offset with its hash and its file ranges; the parts cover
    # each file exactly.
    pack = (out / "gamefiles.br").read_bytes()
    content = decode(pack, tmp)
    check(manifest["gamefiles"] == {"path": "gamefiles.br", "size": len(pack), "sha256": hashlib.sha256(pack).hexdigest(),
                                    "length": len(content), "content_sha256": hashlib.sha256(content).hexdigest()},
          f"gamefiles {manifest['gamefiles']}")
    placed = {}
    for path, entry in files.items():
        if "no-bytes" in entry["flags"]:
            continue
        source = made[path[3:].replace("\\", "/")] if path.startswith("D:") else made[path[7:].replace("\\", "/")]
        covered = []
        for part in entry["parts"]:
            ranges = part.get("ranges") or [[part["offset"], part["length"]]]
            check(("offset" in part) != ("ranges" in part), f"{path}: offset or ranges")
            check(placed.setdefault(part["sha256"], (part["at"], part["length"])) == (part["at"], part["length"])
                  and "compressed" not in part, f"{path}: one place per part")
            raw = content[part["at"]:part["at"] + part["length"]]
            check(hashlib.sha256(raw).hexdigest() == part["sha256"] and len(raw) == part["length"], f"{path}: part hash")
            check(raw == b"".join(source[o:o + n] for o, n in ranges), f"{path}: part bytes")
            covered += ranges
        covered.sort()
        at = 0
        for o, n in covered:
            check(o == at and n > 0, f"{path}: ranges {covered}")
            at = o + n
        check(at == len(source), f"{path}: covered {at} of {len(source)}")
    order = []
    for entry in sorted(files.values(), key=lambda e: (os.path.splitext(e["path"])[1].upper(), e["path"].upper())):
        order += [p["sha256"] for p in entry["parts"] if p["sha256"] not in order]
    at = 0
    for sha in order:
        check(placed[sha][0] == at, f"part {sha} at {placed[sha][0]}, expected {at}")
        at += placed[sha][1]
    check(at == len(content) and report["parts"] == len(placed) and report["parts_compressed_bytes"] == len(pack),
          "gamefiles.br: the parts in the order of the files by extension and path, nothing else")
    check(sorted(p.name for p in out.iterdir() if p.is_file() and p.suffix == ".br") == ["gamefiles.br"], "one .br file")

    # The VOL split and deduplication.
    shell0, shell1 = files["D:\\VOL\\SHELL0.VOL"], files["D:\\VOL\\SHELL1.VOL"]
    check(shell0["flags"] == ["vol"] and len(shell0["parts"]) == 4 and len(shell1["parts"]) == 4, "member parts plus one rest part")
    check(len(shell0["parts"][-1]["ranges"]) == 4 and shell0["parts"][-1]["ranges"][0][0] == 0, "the rest: header and block bytes")
    check(files["C:\\ES2\\VOL\\SHELL0.VOL"]["parts"] == shell0["parts"], "the installation copy shares the parts")
    voice = files["D:\\SIMVOICE\\TM1_0001.WAV"]["parts"][0]["sha256"]
    check(files["D:\\SIMVOICF\\TM1_0001.WAV"]["parts"][0]["sha256"] == voice
          and files["D:\\SIMVOICG\\TM1_0001.WAV"]["parts"][0]["sha256"] == voice, "the voice folders share a part")
    members0 = {p["sha256"] for p in shell0["parts"][:-1]}
    members1 = {p["sha256"] for p in shell1["parts"][:-1]}
    check(voice in members0 and voice in members1, "a VOL member equal to a loose file shares its part")
    check(files["D:\\TAPES\\DEMO1.TAP"]["parts"][0]["sha256"] in members1, "a member equal to another loose file")
    check(files["D:\\EMPTY.TXT"]["parts"] == [] and files["D:\\EMPTY.TXT"]["size"] == 0, "an empty file has no part")
    check(report["part_references"] > report["parts"], "references exceed stored parts")

    # The language entries (what prepare-native.ps1 -Language writes).
    german = manifest["languages"]["G"]
    check(["C:\\ES2\\ERROR.STR", "D:\\GERMAN\\ERROR.GER"] in german["copies"]
          and ["C:\\ES2\\DATA\\MISSION.STR", "D:\\GERMAN\\MISSION.GER"] in german["copies"]
          and ["C:\\ES2\\GERMAN\\BILLBRD\\LOAD1.BMP", "D:\\GERMAN\\BILLBRD\\LOAD1.BMP"] in german["copies"], "German copies")
    check(not any("ES2GUIDE" in c[0] for c in german["copies"]), "no help file in the language copy")
    check(german["directories"] == ["C:\\ES2\\GERMAN", "C:\\ES2\\GERMAN\\BILLBRD"], f"{german['directories']}")
    check(german["writes"] == {"C:\\ES2\\DATA\\LANGUAGE.CFG": "G", "C:\\ES2\\DATA\\DRIVE.CFG": "D:\r\nC:\\ES2\r\n"}, "writes")
    check(sorted(manifest["languages"]) == ["E", "F", "G"], "three languages")
    check(all(c[1] in files for lang in manifest["languages"].values() for c in lang["copies"]), "copies name base files")

    # Media, CD music and root files.
    check(report["media"] == ["avf/intr_pt1.audio.webm", "c1.audio.webm", "c1.webm", "manifest.json"]
          and report["media_skipped"] == ["report.txt"], f"media {report['media']} {report['media_skipped']}")
    check((out / "media" / "avf" / "intr_pt1.audio.webm").read_bytes() == b"f", "media copied")
    check(sorted(p.name for p in (out / "cd").iterdir()) == sorted(site.CD_AUDIO_FILES), "CD music copied")
    check((out / "vfs.wasm").read_bytes() == b"vfs.wasm", "root file copied")
    check("vfs module" not in report["absent"] and "es2sim module" in report["absent"], f"absent {report['absent']}")

    # Determinism: another build, and a rebuild in place.
    other = site.build(cd, tmp / "site2", BROTLI_PACK, media, audio, root_files)
    check(other["tree_sha256"] == report["tree_sha256"], "two builds, one tree hash")
    again = site.build(cd, out, BROTLI_PACK, media, audio, root_files, clean=True)
    check(again["tree_sha256"] == report["tree_sha256"], "a rebuild in place")
    check(again["site_bytes"] == sum(p.stat().st_size for p in out.rglob("*") if p.is_file()), "site size")
    bare = site.build(cd, tmp / "site3", BROTLI_PACK)
    check(bare["tree_sha256"] != report["tree_sha256"] and "media (--media)" in bare["absent"]
          and "CD music (--cd-audio)" in bare["absent"], "a site without media")

    # --out safety.
    raises(lambda: site.build(cd, out, BROTLI_PACK), "not empty")
    foreign = tmp / "foreign"
    foreign.mkdir()
    (foreign / "keep.txt").write_bytes(b"keep")
    raises(lambda: site.build(cd, foreign, BROTLI_PACK, clean=True), "holds no earlier site")
    check((foreign / "keep.txt").read_bytes() == b"keep", "a foreign directory stays")
    raises(lambda: site.build(cd, tmp / "s4", BROTLI_PACK, files=[tmp / "vfs.js", tmp / "vfs.js"]), "given twice")
    renamed = site.build(cd, tmp / "s18", BROTLI_PACK, files=[f"es2shell.wasm={tmp / 'vfs.wasm'}", tmp / "vfs.js"])
    check((tmp / "s18" / "es2shell.wasm").read_bytes() == b"vfs.wasm" and not (tmp / "s18" / "vfs.wasm").exists()
          and "es2shell module" not in renamed["absent"] and renamed["files"] == ["es2shell.wasm", "vfs.js"],
          f"NAME=PATH puts a file under NAME {renamed['files']}")
    raises(lambda: site.build(cd, tmp / "s19", BROTLI_PACK, files=[f"es2shell.wasm={tmp / 'vfs.wasm'}", f"es2shell.wasm={tmp / 'vfs.js'}"]),
           "given twice")

    # The page, and the self-test page only with --selftest.
    page_files = [tmp / name for name in ("index.html", "app.js", "sw.js")]
    selftest_files = [tmp / name for name in site.SELFTEST_FILES]
    for f in page_files + selftest_files:
        f.write_bytes(f.name.encode())
    page = site.build(cd, tmp / "s10", BROTLI_PACK, files=page_files)
    check(not page["selftest"] and not any(r.startswith(("page", "service worker")) for r in page["absent"])
          and not (tmp / "s10" / "selftest.html").exists(), f"the page {page['absent']}")
    for f in selftest_files:
        raises(lambda: site.build(cd, tmp / f"s11{f.stem}", BROTLI_PACK, files=page_files + [f]), "needs --selftest")
    raises(lambda: site.build(cd, tmp / "s12", BROTLI_PACK, files=page_files, selftest=True), "--selftest without")
    local = site.build(cd, tmp / "s13", BROTLI_PACK, files=page_files + selftest_files, selftest=True)
    check(local["selftest"] and (tmp / "s13" / "selftest.html").read_bytes() == b"selftest.html"
          and local["tree_sha256"] != page["tree_sha256"], "the self-test page with --selftest")
    suites = tmp / "selftest_suites.json"
    suites.write_bytes(b"{}")
    raises(lambda: site.build(cd, tmp / "s20", BROTLI_PACK, files=page_files + [suites]), "needs --selftest")
    with_suites = site.build(cd, tmp / "s21", BROTLI_PACK, files=page_files + selftest_files + [suites], selftest=True)
    check(with_suites["selftest"] and (tmp / "s21" / "selftest_suites.json").read_bytes() == b"{}",
          "the suite replays with --selftest")

    # The game for a host page: the code at the root, the raw game data in data/.
    embed_files = [tmp / name for name in ("embed.mjs", "worker.js")] + [tmp / "vfs.wasm"]
    for f in embed_files[:2]:
        f.write_bytes(f.name.encode())
    embed = site.build(cd, tmp / "e1", None, media, audio, embed_files, embed=True)
    data = tmp / "e1" / "data"
    raw = json.loads((data / "manifest.json").read_text(encoding="utf-8"))
    check(embed["embed"] and not (tmp / "e1" / "manifest.json").exists() and not any((tmp / "e1").rglob("*.br")),
          "embed: no manifest and no .br at the root")
    check((data / "gamefiles.bin").read_bytes() == content, "embed: gamefiles.bin is the content gamefiles.br decodes to")
    sha = hashlib.sha256(content).hexdigest()
    check(raw["gamefiles"] == {"path": "gamefiles.bin", "size": len(content), "sha256": sha, "length": len(content),
                               "content_sha256": sha} and "brotli_quality" not in raw, f"embed: gamefiles {raw['gamefiles']}")
    check(raw["files"] == manifest["files"] and raw["languages"] == manifest["languages"]
          and raw["directories"] == manifest["directories"], "embed: the same trees and parts")
    check((data / "media" / "avf" / "intr_pt1.audio.webm").read_bytes() == b"f"
          and sorted(p.name for p in (data / "cd").iterdir()) == sorted(site.CD_AUDIO_FILES), "embed: media and CD music in data/")
    check(sorted(p.name for p in (tmp / "e1").iterdir() if p.is_file()) == ["embed.mjs", "vfs.wasm", "worker.js"],
          "embed: the code at the root")
    check(embed["parts_compressed_bytes"] is None and "host page module (embed.mjs)" not in embed["absent"]
          and "es2sim module" in embed["absent"] and not any(r.startswith(("page", "vfs")) for r in embed["absent"]),
          f"embed: absent {embed['absent']}")
    again = site.build(cd, tmp / "e1", None, media, audio, embed_files, clean=True, embed=True)
    check(again["tree_sha256"] == embed["tree_sha256"], "embed: a rebuild in place")
    raises(lambda: site.build(cd, tmp / "e2", None, files=page_files, embed=True), "a file of the landing page")
    raises(lambda: site.build(cd, tmp / "e3", None, files=[f"data={tmp / 'vfs.js'}"], embed=True), "reserved")
    raises(lambda: site.build(cd, tmp / "e4", None, files=selftest_files, selftest=True, embed=True), "no self-test page")
    raises(lambda: site.build(cd, tmp / "e5", None), "--brotli-pack is needed")
    result = subprocess.run([sys.executable, "-B", str(SCRIPT), "--cd", str(cd), "--out", str(tmp / "e6"), "--embed"],
                            capture_output=True, text=True)
    check(result.returncode == 0 and (tmp / "e6" / "data" / "gamefiles.bin").is_file(), result.stdout + result.stderr)

    # The limits.
    limit = site.MAX_FILE_BYTES
    site.MAX_FILE_BYTES = 4000
    raises(lambda: site.build(cd, tmp / "s5", BROTLI_PACK), "over 4000")
    site.MAX_FILE_BYTES = limit
    limit = site.MAX_SITE_BYTES
    site.MAX_SITE_BYTES = report["site_bytes"]
    raises(lambda: site.build(cd, tmp / "s6", BROTLI_PACK, media, audio, root_files), "not below")
    site.MAX_SITE_BYTES = limit

    # Missing inputs and a broken archive.
    (audio / "track07.opus").unlink()
    raises(lambda: site.build(cd, tmp / "s7", BROTLI_PACK, cd_audio=audio), "no track07.opus")
    broken = bytearray(made["VOL/SHELL1.VOL"])
    broken[-12:] = b""
    (cd / "VOL" / "SHELL1.VOL").write_bytes(bytes(broken))
    raises(lambda: site.build(cd, tmp / "s8", BROTLI_PACK), "beyond the end")
    broken = bytearray(made["VOL/SHELL1.VOL"])
    broken[-1] ^= 1
    (cd / "VOL" / "SHELL1.VOL").write_bytes(bytes(broken))
    raises(lambda: site.build(cd, tmp / "s14", BROTLI_PACK), "no suffix byte")
    (cd / "VOL" / "SHELL1.VOL").write_bytes(made["VOL/SHELL1.VOL"])

    # The command line.
    (cd / "VOL" / "SHELL1.VOL").write_bytes(made["VOL/SHELL1.VOL"])
    result = subprocess.run([sys.executable, "-B", str(SCRIPT), "--cd", str(cd), "--out", str(tmp / "s9"),
                             "--brotli-pack", str(BROTLI_PACK), "--report", str(tmp / "r.json")],
                            capture_output=True, text=True)
    check(result.returncode == 0 and f"tree sha256 {bare['tree_sha256']}" in result.stdout, result.stdout + result.stderr)
    check(json.loads((tmp / "r.json").read_text())["tree_sha256"] == bare["tree_sha256"], "the report file")
print(f"{checks} checks passed")
