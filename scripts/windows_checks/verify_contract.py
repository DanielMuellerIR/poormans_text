#!/usr/bin/env python3
"""Vergleicht eine lokale CLI mit der öffentlichen macOS-Schnittstelle und dem Fastra-Vertrag."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import unicodedata
import zipfile
from verify_cli import write_xlsx


def ensure(ok, detail):
    if not ok:
        raise AssertionError(detail)


def run(cli, *args, status=0, json_result=True):
    command = [cli, *args]
    process = subprocess.run(command, capture_output=True, timeout=120)
    ensure(process.returncode == status, (command, process.returncode, process.stderr[:512], process.stdout[:512]))
    if not json_result:
        return process.stdout.decode("utf-8")
    response = json.loads(process.stdout)
    ensure(response["ok"] == (status == 0), response.get("error"))
    if status != 0:
        ensure(bool(response["error"]), command)
    return response, process.stderr.decode("utf-8")


def verify_options(cli):
    baseline = json.loads(Path(__file__).with_name("reference.json").read_bytes())
    help_text = run(cli, "--help", json_result=False)
    options = set(re.findall(r"--[a-z][a-z-]+", help_text))
    missing = set(baseline["options"]) - options
    ensure(not missing, f"Fehlende Optionen: {sorted(missing)}")
    catalog, _ = run(cli, "--formats", "--json")
    version = run(cli, "--version", json_result=False).strip()
    ensure(version.endswith(" " + catalog["version"]), (version, catalog["version"]))
    entries = {item["format"]: item for item in catalog["formats"]}
    ensure(len(entries) == len(catalog["formats"]), "Doppelte Kennungen")
    ensure(not baseline["formats"].keys() - entries.keys(), "Formatfamilie fehlt")
    deltas = {}
    for family, spec in baseline["formats"].items():
        entry = entries[family]
        ensure(isinstance(entry["available"], bool), entry)
        ensure(entry["available"] or entry["unavailableReason"], entry)
        ensure(set(spec["containers"]) <= set(entry["containers"]), entry)
        absent = sorted(set(spec["extensions"]) - set(entry["extensions"]))
        if absent:
            ensure(family == "image" and set(absent) <= {"heic", "webp"}, (family, absent))
            deltas[family] = absent
    return dict(version=catalog["version"], options=len(baseline["options"]), families=len(entries),
                absentExtensions=deltas, unavailable=[key for key, entry in entries.items() if not entry["available"]])


def verify_calls(cli, root):
    source = root / "Grüße % & 東京.csv"
    content = "Name,Value\r\nProbe,123\r\n".encode()
    source.write_bytes(content)
    output = root / "Pfad & Ergebnis"
    response, progress = run(cli, "--progress", "--json", "--output", output, "--", source)
    ensure(response["version"] and response["assets"] == [], response)
    ensure(progress.startswith("Progress: ") and source.name in unicodedata.normalize("NFC", progress), progress[:300])
    for key in ("input", "outputDirectory", "markdownFile"):
        ensure(Path(response[key]).is_absolute(), response[key])
    ensure(Path(response["input"]).samefile(source), "Falsche Quell-URL")
    ensure(Path(response["outputDirectory"]).samefile(output), "Falscher Zielordner")
    ensure(Path(response["markdownFile"]).parent.samefile(output), "Markdown außerhalb des Ziels")
    direct = run(cli, "--stdout", "--", source, json_result=False)
    ensure("Probe" in direct and "123" in direct and "Progress:" not in direct, direct)
    bundle = root / "Probe.textbundle"
    details, _ = run(cli, "--json", "--report", "--source-map", "--frontmatter", "--textbundle",
                     "--spreadsheet-format", "tsv", "--output", bundle, "--", source)
    ensure(details["sourceIdentity"]["sha256"] == hashlib.sha256(content).hexdigest(), details["sourceIdentity"])
    ensure(details["sourceMappings"] and details["outputFiles"], "Fehlende Zuordnung")
    ensure((bundle / "info.json").is_file() and (bundle / "text.md").is_file(), "Unvollständiges Textbundle")
    ensure(not (bundle / "text.md").read_text(encoding="utf-8").startswith("---"), "Leere Metadaten")
    workbook = root / "Metadaten.xlsx"
    write_xlsx(workbook)
    with zipfile.ZipFile(workbook, "a", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("docProps/core.xml", '<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Ledger 278</dc:title></cp:coreProperties>')
    converted, _ = run(cli, "--json", "--frontmatter", "--", workbook)
    markdown = Path(converted["markdownFile"]).read_text(encoding="utf-8")
    ensure(markdown.startswith("---") and "Ledger 278" in markdown.split("---")[1], markdown[:180])
    ensure("Probe\t123" in (bundle / "text.md").read_text(encoding="utf-8"), "Kein TSV")
    ensure(json.loads(Path(details["reportFile"]).read_bytes())["format"] == "csv", "Format im Bericht")
    second = root / "Zweite.csv"
    second.write_bytes(content)
    batch, _ = run(cli, "--progress", "--json", "--jobs", "2", "--", source, second)
    ensure(len(batch["results"]) == 2 and all(Path(item["input"]).samefile(path) for item, path in zip(batch["results"], (source, second))), "Stapelreihenfolge")
    ensure(all(item["ok"] for item in batch["results"]), batch)
    run(cli, "--json", "--stdout", source, status=64)
    run(cli, "--json", "--output", output, source, status=73)
    run(cli, "--json", root / "missing.csv", status=66)
    broken = root / "broken.xlsx"
    broken.write_bytes(b"not-a-zip")
    run(cli, "--json", broken, status=65)
    rtf = root / "test.rtf"
    rtf.write_bytes(b"{\\rtf1\\ansi Probe}")
    run(cli, "--json", "--pandoc", root / "not-installed.exe", rtf, status=69)
    if os.name == "nt" and (cli.parent / "Pandoc" / "pandoc.exe").is_file():
        # Der Grenzwert liegt unter dem ersten Warteintervall des Helfers.
        timed_out = root / "abgebrochen"
        run(cli, "--json", "--timeout", "0.001", "--output", timed_out, rtf, status=124)
        ensure(not timed_out.exists(), "Das Zeitlimit hinterließ eine Ausgabe.")
    ensure(source.read_bytes() == second.read_bytes() == content, "Geänderte Quellen")


def verify_batch_and_literal(cli, root):
    sources = [root / "Plan.csv", root / "Plan.tsv", root / "Plan-2.csv"]
    payload = b"Name,Value\nProbe,123\n"
    for path in sources:
        path.write_bytes(payload)
    output = root / "Planned"
    args = ["--json", "--jobs", "auto", "--output", output, "--", *sources]
    plan, _ = run(cli, "--plan", *args)
    rows = plan["results"]
    ensure(not output.exists(), "Vorprüfung hat das Ziel angelegt")
    ensure([entry["conflict"] for entry in rows] == [False, True, False], rows)
    alternative = Path(rows[1]["suggestedOutputDirectory"])
    ensure(alternative == output / "Plan-3-markdown", alternative)
    ensure(all(Path(row["outputDirectory"]).is_absolute() for row in rows), rows)
    result, _ = run(cli, "--rename-conflicts", *args)
    ensure(all(item["ok"] for item in result["results"]), result)
    ensure(Path(result["results"][1]["outputDirectory"]).samefile(alternative), result)
    ensure(all(path.read_bytes() == payload for path in sources), "Geänderte Stapelquelle")

    literal = root / "Literal.txt"
    text = "# Titel\n" + "🌻東京ß" * 48_001 + "\n<a href='https://example.invalid'>Link</a>\n"
    literal.write_bytes(text.encode())
    markdown = run(cli, "--literal-text", "--stdout", "--", literal, json_result=False)
    fence = chr(96) * 3 + "\n"
    ensure(markdown == fence + text + fence, "Veränderte Klartextausgabe")
    ensure(literal.read_bytes() == text.encode(), "Geänderte Klartextquelle")


def verify_without_tools(cli, root):
    # Die gekapselte Kopie enthält nur die CLI und Laufzeit-DLLs.
    # Keines der installierten oder gebündelten Programme wird umbenannt.
    bare = root / "ohne Hilfsprogramme"
    bare.mkdir()
    target = bare / cli.name
    shutil.copyfile(cli, target)
    for library in cli.parent.glob("*.dll"):
        shutil.copyfile(library, bare / library.name)
    catalog, _ = run(target, "--json", "--formats")
    entries = {item["format"]: item for item in catalog["formats"]}
    for family in ("doc", "rtf", "pdf", "image"):
        entry = entries[family]
        ensure(not entry["available"] and entry.get("unavailableReason"), (family, entry))
    ensure(entries["csv"]["available"], "CSV ohne Hilfsprogramme deaktiviert")
    source = bare / "test.rtf"
    source.write_bytes(b"{\\rtf1\\ansi Test}")
    out = bare / "ausgabe"
    run(target, "--json", "--output", out, "--", source, status=69)
    ensure(not out.exists(), "Verwaiste Ausgabe bei fehlendem Pandoc")
    source = bare / "test.csv"
    source.write_text("Name,Value\nProbe,123\n", encoding="utf-8")
    ensure("Probe" in run(target, "--stdout", "--", source, json_result=False), "CSV ohne Werkzeuge")
    # Windows 11 kann emulierte EXE- und DLL-Abbilder auch nach Prozessende
    # noch sperren. Nur den eigenen Testordner und nur bei Sperren erneut löschen.
    # XtaCache kann unter Last noch mehrere Minuten auf der Kopie arbeiten.
    until = time.monotonic() + 300
    while True:
        try:
            shutil.rmtree(bare)
            break
        except PermissionError as error:
            if getattr(error, "winerror", None) not in (5, 32) or time.monotonic() >= until:
                raise
            time.sleep(0.5)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    parser.add_argument("--clean-path", action="store_true", help="Nur Windows-Systempfade im Suchpfad")
    args = parser.parse_args()
    cli = args.cli.resolve(strict=True)
    if args.clean_path:
        ensure(os.name == "nt", "--clean-path benötigt Windows")
        system = Path(os.environ["SystemRoot"])
        os.environ["PATH"] = os.pathsep.join(map(str, (system / "System32", system)))
        for key in list(os.environ):
            if key.upper().startswith(("DOTNET_", "SWIFT_", "VCTOOLS", "VSINSTALLDIR", "SDKROOT")):
                del os.environ[key]
    result = verify_options(cli)
    with tempfile.TemporaryDirectory(prefix="pmt-contract-") as work:
        verify_calls(cli, Path(work).resolve())
        verify_batch_and_literal(cli, Path(work).resolve())
        if args.clean_path:
            verify_without_tools(cli, Path(work).resolve())
            result["withoutTools"] = True
    print(json.dumps(result, ensure_ascii=True))


if __name__ == "__main__":
    main()
