"""为 1.0.1 补充新增依赖的对应源码，核验并生成四个公开附件。"""
from pathlib import Path
from hashlib import sha256
from zipfile import ZipFile, ZIP_DEFLATED
import gzip
import os
import shutil
import subprocess
import tarfile
import urllib.request

out = Path(os.environ["RUNNER_TEMP"]) / "kiloguard-publish"
out.mkdir()
prefix = "kiloguard-1.0.1"
client = Path("build/windows/x64/runner/Release")
old = Path(os.environ["RUNNER_TEMP"]) / "kiloguard-1.0.0-dependency-sources.zip"


def digest(path):
    with path.open("rb") as f:
        value = sha256()
        for block in iter(lambda: f.read(1048576), b""):
            value.update(block)
        return value.hexdigest()


if digest(old) != "64b8021b799db13caff7ccc594b338704e054367bf8a317d12e54c156480d4ea":
    raise ValueError("原依赖包不匹配")
if "version: 1.0.1+2" not in Path("pubspec.yaml").read_text(encoding="utf8"):
    raise ValueError("版本不匹配")
name = "http2-3.2.1.tar.gz"
url = "https://pub.dev/api/archives/" + name
archive = out.parent / name
with urllib.request.urlopen(url, timeout=60) as response, archive.open("wb") as dest:
    shutil.copyfileobj(response, dest)
key = digest(archive)
if key != "b53a9c7593fa2303ee84b9bf56a333994878b12f21853a211664163606cbc823":
    raise ValueError("http2 校验失败")
with tarfile.open(archive) as t:
    notice = t.extractfile("LICENSE").read()
(client / "http2-license.txt").write_bytes(notice)
with ZipFile(old) as z, ZipFile(out / (prefix + "-dependency-sources.zip"), "w") as dest:
    for item in z.infolist():
        if item.filename in ("sha256.txt", "readme.txt", "dependency-notices.txt", "upstream-sha256.txt"):
            continue
        dest.writestr(item.filename, z.read(item))
    dest.write(archive, name)
    text = z.read("readme.txt").replace(b"KiloGuard 1.0.0", b"KiloGuard 1.0.1")
    dest.writestr("readme.txt", text)
    notices = z.read("dependency-notices.txt") + b"\n\nhttp2 3.2.1\n" + notice
    (client / "dependency-notices.txt").write_bytes(notices)
    dest.writestr("dependency-notices.txt", notices)
    line = f"{key}  {name}  {url}\n".encode()
    upstream = z.read("upstream-sha256.txt").rstrip() + b"\n" + line
    dest.writestr("upstream-sha256.txt", upstream)
    manifest = z.read("sha256.txt").decode("utf-8-sig").splitlines()
    for i, entry in enumerate(manifest):
        for file, data in [("readme.txt", text), ("dependency-notices.txt", notices), ("upstream-sha256.txt", upstream)]:
            if entry.endswith("  " + file):
                manifest[i] = sha256(data).hexdigest() + "  " + file
    dest.writestr("sha256.txt", "\n".join(manifest) + f"\n{key}  {name}\n")

for file in ["LICENSE", "NOTICE", "README.md", "THIRD_PARTY_NOTICES.md", "COPYING.LESSER"]:
    shutil.copyfile(file, client / file)
(client / "flutter-notices.txt").write_bytes(gzip.decompress((client / "data/flutter_assets/NOTICES.Z").read_bytes()))
config = client / "portable_config"
config.mkdir(exist_ok=True)
(config / "mpv.conf").write_bytes(b"volume-max=400\nmsg-level=all=warn\nvideo=no\nsub-auto=no\n")
with ZipFile(out / (prefix + "-windows-x64.zip"), "w", ZIP_DEFLATED) as z:
    for file in sorted(client.rglob("*")):
        if file.is_file():
            if file.suffix.lower() in (".pdb", ".hive", ".log", ".db") or file.match("*mpv*.dll"):
                raise ValueError(file.name)
            z.write(file, prefix + "/" + file.relative_to(client).as_posix())
subprocess.run(["git", "archive", "--format=zip", "--prefix=" + prefix + "/", "-o",
                str(out / (prefix + "-source.zip")), "HEAD"], check=True)
with (out / "sha256.txt").open("w", encoding="utf8", newline="\n") as f:
    for path in sorted(out.glob("*.zip")):
        with ZipFile(path) as z:
            if z.testzip() is not None:
                raise ValueError("归档损坏")
        print(digest(path), path.name, sep="  ", file=f)
