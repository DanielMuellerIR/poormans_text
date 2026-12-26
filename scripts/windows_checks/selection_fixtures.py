#!/usr/bin/env python3
"""Erzeugt mehrteilige Dokumente für die GUI und prüft die Auswahl mit der Referenz-CLI."""

import argparse
import hashlib
import json
import re
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

sys.dont_write_bytecode = True
from format_fixtures import OPENXML, RELATIONSHIPS, epub, package, powerpoint
from verify_cli import image_bytes, require, write_xlsx
from verify_options import inspect
from verify_receipts import pdf_objects


def read_parts(path):
    with zipfile.ZipFile(path) as source:
        return {entry: source.read(entry) for entry in source.namelist()}


def workbook(destination, scratch):
    # Der volle Import muss auch Daten außerhalb des Bereichs enthalten.
    path = scratch / "single.xlsx"
    write_xlsx(path)
    parts = read_parts(path)
    parts["xl/workbook.xml"] = parts["xl/workbook.xml"].replace(
        b"</sheets>", b'<sheet name="Hidden" state="hidden" sheetId="2" r:id="rId2"/></sheets>')
    key = "xl/_rels/workbook.xml.rels"
    parts[key] = parts[key].replace(b"</Relationships>", (
        f'<Relationship Id="rId2" Type="{RELATIONSHIPS}/worksheet" Target="worksheets/sheet2.xml"/>'
        '</Relationships>').encode())
    parts["xl/worksheets/sheet2.xml"] = parts["xl/worksheets/sheet1.xml"].replace(b"Erster", b"HIDDENMARKER")
    parts["[Content_Types].xml"] = parts["[Content_Types].xml"].replace(b"</Types>", (
        '<Override PartName="/xl/worksheets/sheet2.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>').encode())
    package(destination, parts)


def slides(destination, scratch):
    path = scratch / "plain.pptx"
    powerpoint(path)
    parts = read_parts(path)
    # slide1.xml steht an zweiter Stelle der tatsächlichen Folienreihenfolge.
    parts["[Content_Types].xml"] = parts["[Content_Types].xml"].replace(b"</Types>", (
        '<Override PartName="/ppt/notesSlides/notesSlide1.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml"/></Types>').encode())
    parts["ppt/slides/_rels/slide1.xml.rels"] = (
        f'<Relationships xmlns="{OPENXML}/package/2006/relationships">'
        f'<Relationship Id="rId1" Type="{RELATIONSHIPS}/notesSlide" Target="../notesSlides/notesSlide1.xml"/>'
        '</Relationships>')
    parts["ppt/notesSlides/notesSlide1.xml"] = (
        f'<p:notes xmlns:p="{OPENXML}/presentationml/2006/main" xmlns:a="{OPENXML}/drawingml/2006/main">'
        '<p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>'
        '<p:grpSpPr/><p:sp><p:nvSpPr><p:cNvPr id="2" name="Notes"/><p:cNvSpPr/>'
        '<p:nvPr><p:ph type="body"/></p:nvPr></p:nvSpPr><p:spPr/>'
        '<p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>SPEAKERNOTE</a:t></a:r></a:p></p:txBody>'
        '</p:sp></p:spTree></p:cSld></p:notes>')
    package(destination, parts)


def book(destination, scratch):
    path = scratch / "single.epub"
    epub(path, image_bytes())
    parts = read_parts(path)
    mime = parts.pop("mimetype").decode()
    parts["Book/content.opf"] = parts["Book/content.opf"].replace(
        b"</manifest>", b'<item id="intro" href="intro.xhtml" media-type="application/xhtml+xml"/></manifest>'
    ).replace(b"<spine>", b'<spine><itemref idref="intro"/>')
    parts["Book/intro.xhtml"] = (
        '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Introduction</title></head>'
        '<body><h1>INTRODUCTIONMARKER</h1></body></html>')
    parts["Book/nav.xhtml"] = parts["Book/nav.xhtml"].replace(
        b"<ol>", b'<ol><li><a href="intro.xhtml">Introduction</a></li>')
    package(destination, parts, mime)


def pages(destination):
    parts = [b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [4 0 R 6 0 R 8 0 R] /Count 3 >>",
             b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    for number, token in enumerate(("FIRSTPAGE", "MIDDLEPAGE", "LASTPAGE")):
        stream = f"BT /F1 14 Tf 40 400 Td ({token} Document selection example) Tj ET".encode()
        parts.append((f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 360 480] "
                      f"/Resources << /Font << /F1 3 0 R >> >> /Contents {5+2*number} 0 R >>").encode())
        parts.append(f"<< /Length {len(stream)} >>\nstream\n".encode() + stream + b"\nendstream")
    destination.write_bytes(pdf_objects(parts))


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def large_book(destination, scratch):
    # 1000 ist das Importlimit. Ein nicht lesbarer Eintrag liegt innerhalb,
    # der zweite außerhalb der auf 200 Einträge begrenzten Übersicht.
    template = scratch / "template.epub"
    epub(template, image_bytes())
    parts = read_parts(template)
    mime = parts.pop("mimetype").decode()
    chapter = parts.pop("Book/chapter.xhtml")
    manifest, spine = [], []
    for number in range(1, 1001):
        path = f"item{number}.xhtml"
        kind = "text/plain" if number in (3, 800) else "application/xhtml+xml"
        manifest.append(f'<item id="c{number}" href="{path}" media-type="{kind}"/>')
        spine.append(f'<itemref idref="c{number}"/>')
        parts["Book/" + path] = chapter.replace(b"EPUBCHAPTERTOKEN", f"CHAPTER{number:04d}".encode())
    opf = parts["Book/content.opf"].decode()
    opf = opf.replace('<item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>', "".join(manifest))
    parts["Book/content.opf"] = opf.replace('<itemref idref="chapter"/>', "".join(spine))
    parts["Book/nav.xhtml"] = parts["Book/nav.xhtml"].replace(b"chapter.xhtml", b"item1.xhtml")
    package(destination, parts, mime)


def verify_large(cli, source, scratch):
    original = digest(source)
    summary = inspect(cli, "--list-chapters", source)
    require(summary["chapterCount"] == 1000 and summary["chaptersTruncated"] and len(summary["chapters"]) == 200,
            "Unvollständige Kapitelübersicht")
    require(summary.get("unavailableChapterNumbers") == [3, 800], "Nicht lesbare Kapitel fehlen")
    require([c["number"] for c in summary["chapters"] if not c["isReadable"]] == [3],
            "Die sichtbare Liste muss Kapitel 3 sperren")
    require(summary["sourceIdentity"]["sha256"] == original, "Falsche EPUB-Dateibindung")
    invalid = scratch / "invalid"
    failed = subprocess.run([cli, "--json", "--epub-chapters", "799-801", "--output", invalid, "--", source],
                            capture_output=True, timeout=120)
    require(failed.returncode == 65 and json.loads(failed.stdout)["ok"] is False and not invalid.exists(),
            "Nicht lesbares Kapitel 800 wurde nicht ohne Ausgabe abgewiesen")
    output = scratch / "large"
    response = inspect(cli, "--epub-chapters", "1000,799,801,1-2,799", "--output", output, "--", source)
    path = Path(response["markdownFile"]).resolve(strict=True)
    require(output.resolve() in path.parents, path)
    text = path.read_text(encoding="utf-8")
    require(re.findall(r"CHAPTER([0-9]{4})", text) == ["0001", "0002", "0799", "0801", "1000"],
            "Kapitel fehlen, sind doppelt oder stehen in der falschen Reihenfolge")
    require(text.count("](images/image01.png)") == 5, "Verweise auf das gemeinsame Kapitelbild fehlen")
    pictures = list(output.rglob("*.png"))
    require(len(pictures) == 1 and pictures[0].read_bytes() == image_bytes(), "Falsches gemeinsames Kapitelbild")
    require(digest(source) == original, "Eingabe wurde verändert")
    return dict(source=source.name, sha256=original, markdownSha256=digest(path), assetSha256=digest(pictures[0]),
                wanted=["CHAPTER0001", "CHAPTER0002", "CHAPTER0799", "CHAPTER0801", "CHAPTER1000"],
                excluded=["CHAPTER0003", "CHAPTER0800", "CHAPTER0999"], markdown=text)


def generate(cli, root, existing=False):
    if not existing:
        root.mkdir(exist_ok=False)
    with tempfile.TemporaryDirectory() as temp:
        scratch = Path(temp)
        if not existing:
            pages(root / "pages.pdf")
            workbook(root / "sheets.xlsx", scratch)
            slides(root / "slides.pptx", scratch)
            book(root / "book.epub", scratch)
            large_book(root / "large.epub", scratch)
        cases = [
            ("pages", "pages.pdf", ["--pdf-pages", "1,3"], ["FIRSTPAGE", "LASTPAGE"], ["MIDDLEPAGE"]),
            ("sheets", "sheets.xlsx", ["--sheets", "1", "--cell-range", "A1:B2"],
             ["Erster", "Zweiter", "Büro", "Québec"], ["Dritter", "Fracht", "HIDDENMARKER", "海"]),
            ("notes", "slides.pptx", ["--slides", "2", "--notes", "on"],
             ["SLIDETWOTOKEN", "SPEAKERNOTE"], ["SLIDEONETOKEN"]),
            ("slides", "slides.pptx", ["--slides", "2", "--notes", "off"],
             ["SLIDETWOTOKEN"], ["SLIDEONETOKEN", "SPEAKERNOTE"]),
            ("book", "book.epub", ["--epub-chapters", "2"], ["EPUBBODYTOKEN"], ["INTRODUCTIONMARKER"]),
        ]
        results = {}
        for case, filename, flags, wanted, excluded in cases:
            source = root / filename
            original = digest(source)
            # Die Negativkontrolle muss im vollständigen Ergebnis wirklich vorkommen.
            texts = {}
            for scope, args in [("full", []), ("selection", flags)]:
                output = scratch / f"{case}-{scope}"
                response = inspect(cli, *args, "--output", output, "--", source)
                path = Path(response["markdownFile"]).resolve(strict=True)
                require(output.resolve() in path.parents, path)
                text = path.read_text(encoding="utf-8")
                require(all(s in text for s in wanted), (case, scope, text[:400]))
                require(all((s in text) == (scope == "full") for s in excluded), (case, scope, text[:400]))
                if case == "book":
                    images = list(output.rglob("*.png"))
                    require(len(images) == 1 and images[0].read_bytes() == image_bytes()
                            and images[0].name in text, "EPUB-Bild oder Verweis fehlt")
                texts[scope] = text
            require(original == digest(source), filename)
            results[case] = dict(source=filename, sha256=original, markdown=texts["selection"],
                                 markdownSha256=digest(path),
                                 assetSha256=digest(images[0]) if case == "book" else None,
                                 wanted=wanted, excluded=excluded)
        results["large"] = verify_large(cli, root / "large.epub", scratch)
        reference = root / "reference.json"
        if existing:
            require(results == json.loads(reference.read_bytes()), "Die Ergebnisse weichen von der Mac-Referenz ab")
        else:
            reference.write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print("OK: 5 complete imports, 5 selections, 1000-chapter overview and partial import")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--check", action="store_true", help="Vorhandene Dateien unverändert mit der CLI prüfen")
    args = parser.parse_args()
    generate(args.cli.resolve(strict=True), args.destination, args.check)
