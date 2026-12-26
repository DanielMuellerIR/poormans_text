#!/usr/bin/env python3
"""Prüft die 29 Formatfamilien der CLI mit lokalen Testdokumenten."""

import argparse
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import platform
import re
import subprocess
import sys
import tempfile
from urllib.parse import unquote, urlsplit
import zipfile

sys.dont_write_bytecode = True
from format_fixtures import generate


@dataclass(frozen=True)
class Case:
    family: str
    source: str
    markers: tuple = ()
    resource: bool = False
    documents: tuple = ()
    flags: tuple = ()
    sidecars: tuple = ()
    package: bool = False


WORD_MARKERS = ("Fixture heading ä", "First list item", "Äpfel", "Grüße aus Köln")
SHEET_MARKERS = ("Summary", "Äpfel", "Total", "Details", "First line", "Second line", "Grüße aus Köln")
CASES = (
    Case("rtf", "encoding.rtf", ("RTFMARKER", "Größe", "α")),
    Case("rtfd", "sample.rtfd", ("BEFORETOKEN", "AFTERTOKEN"), True,
         sidecars=("sample.rtfd/TXT.rtf", "sample.rtfd/local.png"), package=True),
    Case("docx", "pandoc.docx", (*WORD_MARKERS, "Footnote content remains readable"), True),
    Case("odt", "pandoc.odt", (*WORD_MARKERS, "Footnote content remains readable"), True),
    Case("doc", "libreoffice.doc", WORD_MARKERS),
    Case("ods", "multisheet.ods", SHEET_MARKERS),
    Case("xlsx", "table.xlsx", ("XLSXTOKEN", "Value", "Größe", "42")),
    Case("xls", "not-word.xls", SHEET_MARKERS),
    Case("odm", "sample.odm", ("ODMINTROTOKEN Grüße", *WORD_MARKERS), True, sidecars=("chapter.odt",)),
    Case("image", "fixture.png", resource=True, flags=("--image-ocr", "off")),
    Case("pdf", "sample.pdf", ("PDF First Content Marker", "PDF Second Content Marker"),
         flags=("--pdf-ocr", "off")),
    Case("pptx", "sample.pptx", ("SLIDEONETOKEN", "SLIDETWOTOKEN")),
    Case("odp", "sample.odp", ("ODPFIRSTTOKEN", "ODPSECONDTOKEN")),
    Case("ipynb", "notebook.ipynb", ("NOTEBOOKTOKEN Größe", "CODETOKEN", "OUTPUTTOKEN")),
    Case("csv", "table.csv", ("Name", "Value", "Größe", "42", "quoted, field", "17")),
    Case("html", "source.html", WORD_MARKERS, True, sidecars=("fixture.png",)),
    Case("webarchive", "sample.webarchive", ("WEBARCHIVETOKEN",), True),
    Case("epub", "sample.epub", ("EPUBCHAPTERTOKEN", "EPUBBODYTOKEN Grüße"), True),
    Case("latex", "sample.tex", ("LATEXHEADTOKEN", "LATEXBODYTOKEN")),
    Case("docbook", "sample.dbk", ("DOCBOOKHEADTOKEN", "DOCBOOKBODYTOKEN")),
    Case("org", "sample.org", ("ORGHEADTOKEN", "ORGBODYTOKEN")),
    Case("mediawiki", "sample.wiki", ("WIKIHEADTOKEN", "WIKIBODYTOKEN")),
    Case("textile", "sample.textile", ("TEXTILEHEADTOKEN", "TEXTILEBODYTOKEN")),
    Case("rst", "sample.rst", ("RSTHEADTOKEN", "RSTBODYTOKEN")),
    Case("fb2", "sample.fb2", ("FBHEADTOKEN", "FBBODYTOKEN")),
    Case("eml", "sample.eml", ("EMLBODYTOKEN Grüße",), True),
    Case("mbox", "sample.mbox", documents=(("MAILONETOKEN café",), ("MAILTWOTOKEN",))),
    Case("enex", "sample.enex", documents=(("NOTEONETOKEN Grüße",), ("NOTETWOTOKEN",))),
    Case("msg", "sample.msg", ("MSGBODYTOKEN Grüße 東京",)),
)


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def cli_json(cli, flags, *arguments):
    result = subprocess.run(
        [str(cli), *flags, *(str(value) for value in arguments), "--json"],
        capture_output=True, timeout=60, check=False,
    )
    try:
        payload = json.loads(result.stdout)
    except ValueError:
        details = (result.stderr or result.stdout).decode("utf-8", errors="replace").strip()
        raise AssertionError(f"Exit {result.returncode}, keine JSON-Antwort. {details[:300]}") from None
    require(isinstance(payload, dict), "CLI-JSON ist kein Objekt.")
    diagnostic = payload.get("error") or result.stderr.decode("utf-8", errors="replace").strip()
    require(result.returncode == 0 and payload.get("ok") is True,
            f"Exit {result.returncode}. {str(diagnostic)[:300]}")
    return payload


def snapshot(directory):
    return {
        item.relative_to(directory).as_posix(): (
            None if item.is_dir() else hashlib.sha256(item.read_bytes()).hexdigest()
        )
        for item in directory.rglob("*")
    }


def file_inventory():
    files = set()
    for case in CASES:
        files.update(f"{case.family}/{name}" for name in case.sidecars)
        if not case.package:
            files.add(f"{case.family}/{case.source}")
    return files


def materialize_sources(root, import_path):
    if import_path is None:
        for case in CASES:
            (root / case.family).mkdir()
        generate(root)
        return
    with zipfile.ZipFile(import_path) as archive:
        members = archive.infolist()
        expected = file_inventory()
        require({item.filename for item in members} == expected and len(members) == len(expected),
                "Das ZIP-Inventar entspricht den vorgesehenen Testquellen nicht.")
        for item in members:
            require(item.file_size <= 1024 * 1024, f"Zu große Testquelle im ZIP: {item.filename}")
            destination = root / item.filename
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(archive.read(item))


def write_corpus(root, output_path):
    contents = [(name, (root / name).read_bytes()) for name in sorted(file_inventory())]
    with zipfile.ZipFile(output_path, "x", zipfile.ZIP_DEFLATED) as archive:
        for name, data in contents:
            member = zipfile.ZipInfo(name)
            member.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(member, data)


def inside_output(value, output):
    path = Path(value).resolve(strict=True)
    require(path.is_file() and output in path.parents, f"Ungültige Ausgabedatei: {path.name}")
    return path


def verify_markers(text, markers):
    # HTML aus Writer enthält auch innerhalb eines Listeneintrags weiche Umbrüche.
    text = " ".join(text.split())
    position = 0
    for marker in markers:
        index = text.find(marker, position)
        require(index >= 0, f"Inhaltsmarke fehlt oder ist an der falschen Position: {marker!r}")
        position = index + len(marker)


def verify_resource(markdown, documents, assets, png):
    require(any(asset.read_bytes() == png for asset in assets), "Bytegenaues PNG-Asset fehlt.")
    correct = {asset for asset in assets if asset.read_bytes() == png}
    for path in (markdown, *documents):
        text = path.read_text(encoding="utf-8")
        for value in re.findall(r"\]\(<?([^\s)>]+)>?(?:\s+\"[^\"]*\")?\)", text):
            link = urlsplit(value)
            relative = Path(unquote(link.path))
            if not link.scheme and not link.netloc and not relative.is_absolute():
                if (path.parent / relative).resolve() in correct:
                    return
    raise AssertionError("Ein relativer Markdown-Link zum PNG-Asset fehlt.")


def result_manifest(output, report, sources):
    # Der Bericht beschreibt auch die Ausgabedateien. Für den Vergleich die
    # Bytes unabhängig davon lesen, einschließlich aller Teildokumente.
    files = snapshot(output)
    del files[report.relative_to(output).as_posix()]
    metadata = json.loads(report.read_bytes())
    return {
        "sources": sources,
        "files": files,
        "markdown": {name: (output / name).read_bytes().decode("utf-8")
                     for name, digest in files.items() if digest and name.endswith(".md")},
        "sourceMappings": metadata["sourceMappings"],
        "omittedMappingCount": metadata["omittedMappingCount"],
        "diagnostics": [item["code"] for item in metadata["diagnostics"]],
    }


def verify_case(cli, common_flags, case, source_root, output, png, *, record=False):
    source_dir = source_root / case.family
    source = source_dir / case.source
    before = snapshot(source_dir)
    try:
        payload = cli_json(cli, common_flags, "--report", *case.flags, "--output", output, source)
        require(Path(payload["input"]).samefile(source), "CLI meldet eine andere Quelle.")
        require(Path(payload["outputDirectory"]).samefile(output), "CLI meldet ein anderes Ausgabeziel.")
        output = output.resolve(strict=True)
        report = inside_output(payload["reportFile"], output)
        detected = json.loads(report.read_text(encoding="utf-8"))["format"]
        require(detected == case.family, f"Erkanntes Format ist {detected!r}.")
        markdown = inside_output(payload["markdownFile"], output)
        text = markdown.read_text(encoding="utf-8")
        verify_markers(text, case.markers)
        documents = []
        if case.documents:
            entries = payload["documents"]
            require(len(entries) == len(case.documents), "Unerwartete Anzahl von Teildokumenten.")
            for index, (entry, markers) in enumerate(zip(entries, case.documents), 1):
                require(entry["sourceIndex"] == index, "Falsche Reihenfolge der Teildokumente.")
                child = inside_output(entry["markdownFile"], output)
                verify_markers(child.read_text(encoding="utf-8"), markers)
                documents.append(child)
            require(len(set(documents)) == len(documents), "Teildokumente teilen sich eine Ausgabedatei.")
        assets = [inside_output(value, output) for value in payload["assets"]]
        if case.resource:
            verify_resource(markdown, documents, assets, png)
        if record:
            return result_manifest(output, report, before)
    finally:
        require(snapshot(source_dir) == before, "Die Konvertierung hat die Quellen verändert.")


def run(args, summary):
    cli = args.cli.resolve(strict=True)
    flags = ("--pandoc", str(args.pandoc.resolve(strict=True))) if args.pandoc else ()
    catalog = cli_json(cli, flags, "--formats")
    summary["version"] = catalog["version"]
    formats = catalog["formats"]
    entries = {item["format"]: item for item in formats}
    require(len(entries) == len(formats), "Der Katalog enthält doppelte Formatkennungen.")
    required_formats = {case.family for case in CASES}
    for family in sorted(entries.keys() - required_formats):
        summary["failed"].append({"format": family, "error": "Fixture für zusätzlichen Katalogeintrag fehlt."})

    results = {}
    with tempfile.TemporaryDirectory(prefix="pmt-conversion-") as directory:
        root = Path(directory).resolve()
        source_root = root / "Quellen Grüße"
        source_root.mkdir()
        materialize_sources(source_root, args.corpus)
        png = (source_root / "image/fixture.png").read_bytes()
        for case in CASES:
            entry = entries.get(case.family, {})
            try:
                require(entry, "Format fehlt im CLI-Katalog.")
                extension = Path(case.source).suffix[1:]
                require(extension in entry["extensions"], f"Erweiterung .{extension} fehlt im Katalog.")
                container = "package" if case.package else "file"
                require(container in entry["containers"], f"Containerart {container!r} fehlt im Katalog.")
                if entry["available"] is False:
                    reason = entry.get("unavailableReason")
                    require(isinstance(reason, str) and reason.strip(), "Grund für fehlende Verfügbarkeit fehlt.")
                    summary["unavailable"].append({"format": case.family, "reason": reason})
                    continue
                require(entry["available"] is True, "Ungültige Verfügbarkeitsangabe im Katalog.")
                results[case.family] = verify_case(
                    cli, flags, case, source_root, root / f"Ergebnis {case.family}", png,
                    record=args.write_results is not None)
                summary["passed"].append(case.family)
            except (AssertionError, KeyError, OSError, TypeError, ValueError, subprocess.SubprocessError) as error:
                summary["failed"].append({"format": case.family, "error": str(error)})
        if args.write_corpus:
            write_corpus(source_root, args.write_corpus)
    if args.write_results and not summary["failed"] and not summary["unavailable"]:
        with args.write_results.open("x", encoding="utf-8", newline="\n") as stream:
            json.dump(results, stream, ensure_ascii=False, sort_keys=True, indent=2)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path, help="Pfad zur ausführbaren CLI")
    parser.add_argument("--pandoc", type=Path, help="Optionaler Pandoc-Pfad für den Konverter")
    corpus = parser.add_mutually_exclusive_group()
    corpus.add_argument("--corpus", type=Path, help="Testquellen aus einem zuvor erzeugten ZIP verwenden")
    corpus.add_argument("--write-corpus", type=Path, help="Testquellen in ein neues ZIP schreiben")
    parser.add_argument("--write-results", type=Path,
                        help="Vollständiges Markdown, Dateihashes, Quellbezüge und Diagnosecodes aller Formate speichern")
    parser.add_argument("--require-all", action="store_true", help="Auch fehlende Verfügbarkeit führt zu Exit 1")
    args = parser.parse_args()
    summary = {"platform": platform.system(), "familyCount": len(CASES), "passed": [],
               "failed": [], "unavailable": []}
    try:
        run(args, summary)
    except (AssertionError, KeyError, OSError, TypeError, ValueError, zipfile.BadZipFile,
            subprocess.SubprocessError) as error:
        summary["error"] = str(error)
    failed = bool(summary["failed"] or "error" in summary or
                  ((args.require_all or args.write_results) and summary["unavailable"]))
    print(json.dumps({"ok": not failed, **summary}, separators=(",", ":")))
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
