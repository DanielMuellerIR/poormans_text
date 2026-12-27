#!/usr/bin/env python3
"""Prüft vier lokale Paketformate, verschobene Laufzeit und Publikationsfehler."""

import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import stat
import subprocess
import tempfile

from conversion_manifest import verify_output_manifest

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--packages", required=True, type=Path)
parser.add_argument("--packager", required=True, type=Path)
parser.add_argument("--evidence", type=Path)
parser.add_argument(
    "--build-umask",
    choices=["022", "077"],
    help="Nur mit unabhängig protokolliertem Paketbau angeben",
)
args = parser.parse_args()
packages = args.packages.resolve()
packager = args.packager.resolve()
suffixes = {
    "arch": ".pkg.tar.zst",
    "tar": ".tar.zst",
    "deb": ".deb",
    "zip": ".zip",
}
files = {
    path: next(
        (kind for kind, suffix in suffixes.items() if path.name.endswith(suffix)), None
    )
    for path in sorted(packages.iterdir())
    if not path.name.endswith((".sha256", ".sig"))
}
assert Counter(files.values()) == Counter(suffixes.keys()), (
    "expected exactly one DEB, Arch, TAR and ZIP package",
    files,
)
records = {}


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def verify_arch_metadata(package, metadata):
    version_match = re.fullmatch(
        r"poormans-text-([0-9]+(?:\.[0-9]+)+)-1-x86_64\.pkg\.tar\.zst", package.name
    )
    assert version_match, ("unexpected Arch package filename", package.name)
    assert metadata.is_file() and not metadata.is_symlink(), (
        "missing Arch metadata",
        package.name,
    )
    version = version_match[1]
    entries = [line.partition(" = ") for line in metadata.read_text().splitlines()]
    for key, expected in {
        "pkgname": "poormans-text",
        "pkgbase": "poormans-text",
        "pkgver": f"{version}-1",
        "arch": "x86_64",
    }.items():
        actual = [value for field, sep, value in entries if field == key and sep]
        assert actual == [expected], (
            "unexpected Arch metadata",
            package.name,
            key,
            actual,
        )
    return version


before = {p.name: digest(p) for p in packages.iterdir()}
for package, kind in files.items():
    expected = package.with_name(package.name + ".sha256").read_text().split()[0]
    assert digest(package) == expected
    assert stat.S_IMODE(package.stat().st_mode) == 0o644
    with tempfile.TemporaryDirectory(prefix="pmt-package-extract-") as temporary:
        root = Path(temporary)
        destination = root / "Paket ü"
        destination.mkdir()
        if kind == "deb":
            subprocess.run(
                ["dpkg-deb", "--extract", str(package), str(destination)], check=True
            )
        elif kind == "zip":
            subprocess.run(
                ["unzip", "-q", str(package), "-d", str(destination)], check=True
            )
        else:
            subprocess.run(
                [
                    "tar",
                    "--zstd",
                    "--same-permissions",
                    "-xf",
                    str(package),
                    "-C",
                    str(destination),
                ],
                check=True,
            )
        metadata = destination / ".PKGINFO"
        arch_version = None
        if kind == "arch":
            arch_version = verify_arch_metadata(package, metadata)
        else:
            assert not metadata.exists() and not metadata.is_symlink(), package.name
        for directory in ["usr", "usr/bin", "usr/lib", "usr/share", "usr/share/doc"]:
            assert stat.S_IMODE((destination / directory).stat().st_mode) == 0o755
        packaged_runtime = destination / "usr/lib/poormans-text"
        markdown_notice = packaged_runtime / "licenses/Markdown-LICENSES.txt"
        original_notice = packager.parent.parent / "App/Markdown-LICENSES.txt"
        if (
            markdown_notice.is_symlink()
            or not markdown_notice.is_file()
            or stat.S_IMODE(markdown_notice.stat().st_mode) != 0o644
            or not markdown_notice.stat().st_size
            or markdown_notice.read_bytes() != original_notice.read_bytes()
        ):
            raise SystemExit(
                f"{package.name}: missing or invalid Markdown-LICENSES.txt"
            )
        assert not (packaged_runtime / "structured-ocr").exists(), (
            "Optional models leaked into base package"
        )
        assert not list(packaged_runtime.glob("ui-old-*")), (
            "Retained GUI backups leaked into package"
        )
        launcher = destination / "usr/bin/poormans-text"
        assert stat.S_IMODE(launcher.stat().st_mode) == 0o755
        version = subprocess.check_output(
            [str(launcher), "--version"], text=True
        ).strip()
        if arch_version is not None:
            assert version == f"Poor Man's Text {arch_version}", (package.name, version)
        source = root / "Quelle ä.csv"
        source.write_text("Name,Value\nÄpfel,12\nBirnen,7\n")
        original = digest(source)
        output = root / "Ergebnis ü"
        p = subprocess.run(
            [str(launcher), "--json", "--report", "--output", str(output), str(source)],
            capture_output=True,
            text=True,
            timeout=30,
        )
        assert p.returncode == 0, (package.name, p.stdout, p.stderr)
        result = json.loads(p.stdout)
        text = Path(result["markdownFile"]).read_text()
        assert "Äpfel" in text and "Birnen" in text and digest(source) == original
        verify_output_manifest(output, result)
        records[package.name] = {
            "sha256": expected,
            "version": version,
            "publicFileModes": True,
            "markdownLicensesSHA256": digest(markdown_notice),
            "relocatedUnicodeLauncher": True,
            "actualCSVConversion": True,
            "sourceAndOutputHashes": True,
        }
collision = subprocess.run(
    [
        str(packager),
        "--no-build",
        "--format",
        "all",
        "--output-directory",
        str(packages),
    ],
    capture_output=True,
    text=True,
    timeout=15,
)
assert collision.returncode == 73
assert before == {p.name: digest(p) for p in packages.iterdir()}
with tempfile.TemporaryDirectory(prefix="pmt-package-parent-") as temporary:
    root = Path(temporary)
    destination = root / "target"
    destination.mkdir()
    alias = root / "alias"
    alias.symlink_to(destination, target_is_directory=True)
    p = subprocess.run(
        [
            str(packager),
            "--no-build",
            "--format",
            "tar",
            "--output-directory",
            str(alias),
        ],
        capture_output=True,
        text=True,
        timeout=15,
    )
    assert p.returncode != 0 and list(destination.iterdir()) == []
result = {
    "formats": records,
    "buildUmask": args.build_umask,
    "publicFileModesVerified": True,
    "optionalModelRuntimeExcluded": True,
    "existingPackagesUnchangedOnCollision73": True,
    "symlinkParentRejectedWithoutOutput": True,
}
if args.evidence:
    args.evidence.write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n")
print(json.dumps(result, indent=2, ensure_ascii=False))
