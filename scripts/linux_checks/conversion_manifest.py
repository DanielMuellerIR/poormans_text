"""Gleicht das gemeldete Manifest mit dem tatsächlichen Ausgabebestand ab."""

import hashlib
from pathlib import Path


def verify_output_manifest(output, response):
    report = output / "conversion-report.json"
    assert Path(response["reportFile"]).resolve() == report.resolve(), (
        "unexpected report path"
    )
    assert report.is_file() and not report.is_symlink(), "missing conversion report"
    inventory = {}
    for path in output.rglob("*"):
        assert not path.is_symlink(), ("unexpected output symlink", path)
        if path.is_file() and path != report:
            inventory[path.relative_to(output).as_posix()] = path

    assert inventory, "missing published output files"
    entries = response["outputFiles"]
    paths = {entry["path"] for entry in entries}
    assert len(paths) == len(entries), "duplicate manifest path"
    assert paths == inventory.keys(), (
        "manifest does not match output files",
        "missing",
        inventory.keys() - paths,
        "unexpected",
        paths - inventory.keys(),
    )
    for entry in entries:
        content = inventory[entry["path"]].read_bytes()
        assert len(content) == entry["byteCount"], ("wrong byte count", entry["path"])
        assert hashlib.sha256(content).hexdigest() == entry["sha256"], (
            "wrong output hash",
            entry["path"],
        )
