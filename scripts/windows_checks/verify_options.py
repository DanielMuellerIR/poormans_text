#!/usr/bin/env python3
"""Kontrolliert Auswahl, Profilübertragung und Änderungsmodi an echten Dateien."""

import argparse
import base64
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

sys.dont_write_bytecode = True
from verify_cli import image_bytes, write_docx, write_xlsx
from verify_formats import materialize_sources, require, snapshot
from verify_receipts import pdf_page


def table_pdf():
    stream = ["1 w", "BT /F1 22 Tf 35 445 Td (Invoice) Tj ET",
              "BT /F1 12 Tf 35 410 Td (Full list of all orders in the last month.) Tj ET"]
    for x in (30, 180, 260):
        stream.append(f"{x} 305 m {x} 380 l S")
    for y in (380, 355, 330, 305):
        stream.append(f"30 {y} m 260 {y} l S")
    for row, (label, price) in enumerate([("Description", "Price"), ("Paper", "42"), ("Pencils", "24")]):
        for x, text in [(40, label), (190, price)]:
            stream.append(f"BT /F1 12 Tf {x} {364 - 25 * row} Td ({text}) Tj ET")
    return pdf_page(0, 1, "\n".join(stream).encode("ascii"))


def inspect(cli, *args):
    process = subprocess.run([cli, "--json", *args], capture_output=True, timeout=120)
    require(process.returncode == 0, (args, process.returncode, process.stderr[:200], process.stdout[:300]))
    return json.loads(process.stdout)


def tracked_docx(root):
    original = root / "plain.docx"
    destination = root / "tracked.docx"
    write_docx(original, image_bytes())
    changes = b"""<w:p>
    <w:del w:id="1" w:author="Alice"><w:r><w:delText>EARLIER</w:delText></w:r></w:del>
    <w:ins w:id="2" w:author="Bob"><w:r><w:t>CURRENT</w:t></w:r></w:ins>
    </w:p>"""
    with zipfile.ZipFile(original) as source, zipfile.ZipFile(destination, "x", zipfile.ZIP_DEFLATED) as target:
        for name in source.namelist():
            content = source.read(name)
            if name == "word/document.xml":
                content = content.replace(b"</w:body>", changes + b"</w:body>")
            target.writestr(name, content)
    return destination


def verify(cli, corpus, root):
    documents = root / "Inputs"
    documents.mkdir()
    materialize_sources(documents, corpus)
    table = documents / "Übersicht.xlsx"
    write_xlsx(table)
    word = tracked_docx(documents)
    grid = documents / "Grid.pdf"
    grid.write_bytes(table_pdf())
    before = snapshot(documents)
    source = lambda name: documents / name
    outputs = []

    def convert(item, flags, yes, no=()):
        target = root / f"Output-{len(outputs)}"
        result = inspect(cli, *flags, "--output", target, "--", item)
        markdown = Path(result["markdownFile"]).resolve(strict=True)
        require(target.resolve() in markdown.parents, markdown)
        text = markdown.read_text(encoding="utf-8")
        for marker in yes:
            require(marker in text, (flags, marker, text[:400]))
        for marker in no:
            require(marker not in text, (flags, marker, text[:400]))
        outputs.append(result)
        return result

    workbook, book = source("ods/multisheet.ods"), source("epub/sample.epub")
    slides, odp = source("pptx/sample.pptx"), source("odp/sample.odp")
    for item, field, prop, names in [
        (workbook, "sheets", "name", ["Summary", "Details & Notes"]),
        (slides, "slides", "title", ["SLIDEONETOKEN", "SLIDETWOTOKEN"]),
        (book, "chapters", "title", ["EPUBCHAPTERTOKEN"]),
    ]:
        result = inspect(cli, "--list-" + field, item)
        require([entry[prop] for entry in result[field]] == names, result[field])
        require(result["sourceIdentity"]["sha256"] == hashlib.sha256(item.read_bytes()).hexdigest(), field)
    convert(workbook, ["--sheets", "2"], ["First line", "Grüße aus Köln"], ["Äpfel"])
    convert(table, ["--sheet-name", "Übersicht", "--cell-range", "A1:B2"],
            ["Erster", "Québec", "Büro"], ["Dritter", "海", "Fracht"])
    convert(slides, ["--slides", "2", "--notes", "off"], ["SLIDETWOTOKEN"], ["SLIDEONETOKEN"])
    convert(odp, ["--slides", "1", "--notes", "on"], ["ODPFIRSTTOKEN"], ["ODPSECONDTOKEN"])
    convert(book, ["--epub-chapters", "1"], ["EPUBBODYTOKEN"])
    for mode, expected, absent in [
        ("accept", ["CURRENT"], ["EARLIER"]), ("reject", ["EARLIER"], ["CURRENT"]),
        ("mark", ["EARLIER", "CURRENT"], []),
    ]:
        convert(word, ["--docx-changes", mode], expected, absent)

    profile = root / "exchange.json"
    first = ["--profiles-directory", root / "One"]
    second = ["--profiles-directory", root / "Two"]
    inspect(cli, *first, "--save-profile", "Basis", "--report", "--textbundle", "--source-map",
            "--frontmatter", "--pdf-dehyphenate", "--pdf-remove-headers-footers")
    inspect(cli, *first, "--profile", "Basis", "--export-profile", profile)
    inspect(cli, *second, "--import-profile", profile)
    result = convert(table, [*second, "--profile", "Basis", "--no-frontmatter", "--no-report",
                             "--no-source-map", "--markdown-folder", "--no-pdf-dehyphenate",
                             "--no-pdf-remove-headers-footers"], ["Fracht"])
    require(not result.get("reportFile") and not result.get("sourceMappings"), result)
    require(not Path(result["markdownFile"]).name == "text.md", result["markdownFile"])
    inspect(cli, *first, "--save-profile", "Slice", "--profile-source", table, "--sheets", "1",
            "--cell-range", "A1:B2")
    convert(table, [*first, "--profile", "Slice"], ["Büro"], ["Fracht"])
    convert(table, [*first, "--profile", "Slice", "--clear-profile-selection"], ["Fracht"])
    pdf = source("pdf/sample.pdf")
    for layout in ("auto", "legacy"):
        convert(pdf, ["--pdf-layout", layout, "--pdf-ocr", "off", "--pdf-pages", "1"],
                ["First Content Marker", "Second Content Marker"])
    convert(grid, ["--pdf-layout", "auto", "--pdf-ocr", "off"],
            ["### Invoice", "| Description | Price |", "| Paper | 42 |", "| Pencils | 24 |"])
    if sys.platform == "win32":
        require(inspect(cli, "--list-pages", pdf)["pdf"]["pageCount"] == 1, "PDF-Seitenzahl")
        for flag, item in [("--preview-page", pdf), ("--preview-frame", source("image/fixture.png"))]:
            preview = inspect(cli, flag, "1", item)["preview"]
            png = base64.b64decode(preview["png"], validate=True)
            require(png.startswith(b"\x89PNG\r\n\x1a\n") and b"IEND" in png, flag)
    require(before == snapshot(documents), "Eine Testquelle wurde geändert.")
    print(f"{len(outputs)} Konvertierungen mit Auswahl, Änderungsmodi, Profilen und PDF-Layout bestanden.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    parser.add_argument("--corpus", type=Path, required=True)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="pmt-options-") as work:
        verify(args.cli.resolve(strict=True), args.corpus, Path(work))
