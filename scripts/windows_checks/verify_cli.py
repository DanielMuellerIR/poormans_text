#!/usr/bin/env python3
"""Prüft eine gebaute Poor Man's Text CLI ohne zusätzliche Python-Pakete."""

import argparse
import base64
import csv
import hashlib
import concurrent.futures
import json
import os
from pathlib import Path
import re
import stat
import shutil
import struct
import subprocess
import tempfile
from urllib.parse import unquote
from xml.sax.saxutils import escape
import zipfile
import zlib


CSV_ROWS = (
    ("KopfA", "KopfB", "KopfC"),
    ("Äpfel", "東京", "étoile"),
    ("Süd", "München", "Größe"),
)
XLSX_ROWS = (
    ("Erster", "Zweiter", "Dritter"),
    ("Büro", "Québec", "海"),
    ("Fracht", "Waren", "Bestand"),
)
DOCX_TEXT = "Dokumentprüfung mit Grüße und 東京"
RELATIONSHIPS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def write_csv(path):
    with path.open("w", encoding="utf-8", newline="") as stream:
        csv.writer(stream).writerows(CSV_ROWS)


def write_office_package(path, parts, main_part, content_types, image=False):
    defaults = '<Default Extension="png" ContentType="image/png"/>' if image else ""
    overrides = "".join(
        f'<Override PartName="/{part}" ContentType="{content_type}"/>'
        for part, content_type in content_types.items()
    )
    manifest = f"""<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  {defaults}{overrides}
</Types>"""
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("[Content_Types].xml", manifest)
        archive.writestr("_rels/.rels", relationship_xml("officeDocument", main_part))
        for name, content in parts.items():
            archive.writestr(name, content)


def relationship_xml(kind, target):
    return f"""<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="{RELATIONSHIPS}/{kind}" Target="{target}"/>
</Relationships>"""


def write_xlsx(path):
    workbook = f"""<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
  xmlns:r="{RELATIONSHIPS}">
  <sheets><sheet name="Übersicht" sheetId="1" r:id="rId1"/></sheets>
</workbook>"""
    rows = []
    for row_number, row in enumerate(XLSX_ROWS, start=1):
        cells = "".join(
            f'<c r="{column}{row_number}" t="inlineStr"><is><t>{escape(value)}</t></is></c>'
            for column, value in zip("ABC", row)
        )
        rows.append(f'<row r="{row_number}">{cells}</row>')
    worksheet = f"""<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <dimension ref="A1:C3"/><sheetData>{"".join(rows)}</sheetData>
</worksheet>"""
    write_office_package(
        path,
        {
            "xl/workbook.xml": workbook,
            "xl/_rels/workbook.xml.rels": relationship_xml("worksheet", "worksheets/sheet1.xml"),
            "xl/worksheets/sheet1.xml": worksheet,
        },
        "xl/workbook.xml",
        {
            "xl/workbook.xml": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml",
            "xl/worksheets/sheet1.xml": "application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml",
        },
    )


def image_bytes():
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header = struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
        + chunk(b"IDAT", zlib.compress(b"\x00\x12\x34\x56")) + chunk(b"IEND", b"")
    )


def write_docx(path, png):
    document = f"""<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
  xmlns:r="{RELATIONSHIPS}"
  xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
  xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
  xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
  <w:body>
    <w:p><w:r><w:t>{escape(DOCX_TEXT)}</w:t></w:r></w:p>
    <w:p><w:r><w:drawing><wp:inline>
      <wp:extent cx="9525" cy="9525"/>
      <wp:docPr id="1" name="Probe" descr="Testbild"/>
      <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">
        <pic:pic>
          <pic:nvPicPr><pic:cNvPr id="1" name="probe.png"/><pic:cNvPicPr/></pic:nvPicPr>
          <pic:blipFill><a:blip r:embed="rId1"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>
          <pic:spPr>
            <a:xfrm><a:off x="0" y="0"/><a:ext cx="9525" cy="9525"/></a:xfrm>
            <a:prstGeom prst="rect"><a:avLst/></a:prstGeom>
          </pic:spPr>
        </pic:pic>
      </a:graphicData></a:graphic>
    </wp:inline></w:drawing></w:r></w:p>
  </w:body>
</w:document>"""
    write_office_package(
        path,
        {
            "word/document.xml": document,
            "word/_rels/document.xml.rels": relationship_xml("image", "media/probe.png"),
            "word/media/probe.png": png,
        },
        "word/document.xml",
        {"word/document.xml": "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"},
        image=True,
    )


def run_cli(cli, *arguments, status=0):
    command = [str(cli), *(str(argument) for argument in arguments), "--json"]
    result = subprocess.run(command, capture_output=True, timeout=90, check=False)
    details = (
        f"{command!r}\nExit-Code {result.returncode}\n"
        f"{result.stdout.decode('utf-8', errors='replace')}\n"
        f"{result.stderr.decode('utf-8', errors='replace')}"
    )
    require(
        result.returncode == status if status is not None else result.returncode != 0,
        f"Unerwarteter Exit-Code.\n{details}",
    )
    try:
        payload = json.loads(result.stdout)
    except ValueError as error:
        raise AssertionError(f"Ungültige JSON-Antwort.\n{details}") from error
    if "--list-sheets" in arguments and status == 0:
        require(isinstance(payload, dict) and payload["sheets"] and payload["sourceIdentity"], details)
    else:
        require(isinstance(payload, dict) and payload.get("ok") is (status == 0), details)
    if status != 0:
        require(bool(payload.get("error")), f"Fehlerdiagnose fehlt.\n{details}")
    return payload


def verify_formats(cli):
    payload = run_cli(cli, "--formats")
    require(bool(payload.get("version")), "Versionsangabe im Formatkatalog fehlt.")
    entries = {entry["format"]: entry for entry in payload["formats"]}
    for extension in ("csv", "xlsx", "docx"):
        entry = entries.get(extension, {})
        require(entry.get("available") is True, f"Format {extension} ist nicht verfügbar: {entry!r}")
        require(extension in entry["extensions"], f"Format {extension} hat keine passende Erweiterung.")


def convert(cli, source, destination):
    payload = run_cli(cli, "--image-ocr", "off", "--output", destination, source)
    require(Path(payload["input"]).samefile(source), f"Falscher Quellpfad in {payload!r}.")
    require(Path(payload["outputDirectory"]).samefile(destination), f"Falscher Ausgabepfad in {payload!r}.")
    markdown = Path(payload["markdownFile"]).resolve(strict=True)
    require(destination.resolve() in markdown.parents, f"Markdown liegt außerhalb des Ziels: {markdown}")
    return markdown, [Path(asset).resolve(strict=True) for asset in payload["assets"]]


def verify_table(markdown, expected):
    rows = []
    for line in markdown.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if stripped.startswith("|") and stripped.endswith("|"):
            cells = tuple(cell.strip() for cell in stripped[1:-1].split("|"))
            if not all(re.fullmatch(r":?-{3,}:?", cell) for cell in cells):
                rows.append(cells)
    require(rows == list(expected), f"Falsche Tabellenzellen in {markdown}: {rows!r}")


def verify_encodings(cli, root, workbook):
    for charset, subject, body in (
        ("ISO-2022-JP", "日本語", "こんにちは"),
        ("UTF-32LE", "Betreff 🌍", "Größe 🐱"),
        ("UTF-32BE", "Betreff 🌍", "Größe 🐱"),
    ):
        def encoded(text):
            return base64.b64encode(text.encode(charset)).decode("ascii")

        source = root / f"{charset}.eml"
        message = "\r\n".join((
            "From: Test <a@example.org>", f"Subject: =?{charset}?B?{encoded(subject)}?=",
            f"Content-Type: text/plain; charset={charset}", "Content-Transfer-Encoding: base64",
            "", encoded(body), "",
        )).encode("ascii")
        source.write_bytes(message)
        markdown, assets = convert(cli, source, root / f"Mail-{charset}")
        text = markdown.read_text(encoding="utf-8")
        require(subject in text and body in text and not assets, f"Falscher Betreff oder Mailtext für {charset}.")
        require(source.read_bytes() == message, f"Mailquelle für {charset} verändert.")

    # Dieselben Zellen in beiden Kodierungen, mit einer Deklaration jenseits
    # der früheren Lesegrenze von 4096 Bytes.
    expected = [tuple(cell.replace("海", "Währung €") for cell in row) for row in XLSX_ROWS]
    for charset in ("windows-1252", "UTF-32BE"):
        source = root / f"{charset}.xlsx"
        with zipfile.ZipFile(workbook) as original, zipfile.ZipFile(source, "x", zipfile.ZIP_DEFLATED) as output:
            for item in original.infolist():
                data = original.read(item)
                if item.filename == "xl/worksheets/sheet1.xml":
                    declaration = f'<?xml version="1.0"{" " * 5000}encoding="{charset}"?>'
                    data = (declaration + data.decode("utf-8").replace("海", "Währung €")).encode(charset)
                output.writestr(item, data)
        before = source.read_bytes()
        markdown, assets = convert(cli, source, root / f"XML-{charset}")
        verify_table(markdown, expected)
        require(not assets and source.read_bytes() == before, f"Unerwartete Assets oder geänderte Quelle für {charset}.")


def verify_document(markdown, assets, png):
    content = markdown.read_text(encoding="utf-8")
    require(content.count(DOCX_TEXT) == 1, f"Falscher Dokumenttext in {markdown}: {content!r}")
    require(len(assets) == 1, f"Genau ein Bild erwartet: {assets!r}")
    asset = assets[0]
    require(markdown.parent in asset.parents, f"Bild liegt außerhalb des Markdown-Verzeichnisses: {asset}")
    require(asset.read_bytes() == png, f"Bildbytes wurden verändert: {asset}")
    links = re.findall(r"!\[[^\]]*\]\(<?([^\s)>]+)>?(?:\s+\"[^\"]*\")?\)", content)
    require(len(links) == 1, f"Genau ein Markdown-Bildlink erwartet: {content!r}")
    link = Path(unquote(links[0]))
    require(not link.is_absolute(), f"Bildlink muss relativ sein: {link}")
    require((markdown.parent / link).samefile(asset), f"Bildlink zeigt auf die falsche Datei: {link}")


def snapshot(directory):
    return {
        item.relative_to(directory): None if item.is_dir() else item.read_bytes()
        for item in directory.rglob("*")
    }


def verify_collision(cli, source, destination):
    (destination / "keep.txt").write_bytes(b"KEEP COLLISION\r\n")
    before = snapshot(destination)
    run_cli(cli, "--output", destination, source, status=73)
    require(snapshot(destination) == before, "Die Kollision hat den bestehenden Ausgabeordner verändert.")


def write_snapshot(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")


def verify_profiles(cli, root, source):
    directory = root / "Profile"
    store = ("--profiles-directory", directory)
    name = "Testprofil"
    save = (*store, "--save-profile", name)
    show = (*store, "--show-profile", name)
    apply = (*store, "--profile", name)
    delete = (*store, "--delete-profile", name)
    old_snapshot = root / "Profil vorher.json"
    current_snapshot = root / "Profil aktuell.json"

    run_cli(cli, *save, "--no-report")
    original = run_cli(cli, *show)["profile"]
    require(original["name"] == name, f"Falsches Profil: {original!r}")
    require(original["options"]["conversionReport"] is False, f"Bericht ist im Profil aktiv: {original!r}")
    write_snapshot(old_snapshot, original)

    run_cli(cli, *save, "--report", "--replace-profile", old_snapshot)
    replacement = run_cli(cli, *show)["profile"]
    require(replacement["options"]["conversionReport"] is True, f"Profil wurde nicht ersetzt: {replacement!r}")
    write_snapshot(current_snapshot, replacement)
    stored_files = snapshot(directory)

    stale_destination = root / "Ausgabe mit altem Profil"
    for arguments, expected_status in (
        ((*save, "--no-report", "--replace-profile", old_snapshot), 74),
        ((*apply, "--expected-profile", old_snapshot, "--output", stale_destination, source), 64),
        ((*delete, "--expected-profile", old_snapshot), 64),
    ):
        failure = run_cli(cli, *arguments, status=expected_status)
        require("profile changed" in failure["error"].lower(), f"Falsche Profildiagnose: {failure!r}")
        require(snapshot(directory) == stored_files, f"Veralteter Snapshot hat den Profilspeicher verändert: {arguments!r}")
    require(not stale_destination.exists(), "Das veraltete Profil hat Ausgabe veröffentlicht.")

    destination = root / "Ausgabe mit aktuellem Profil"
    result = run_cli(cli, *apply, "--expected-profile", current_snapshot, "--output", destination, source)
    verify_table(Path(result["markdownFile"]), CSV_ROWS)
    report = Path(result["reportFile"]).resolve(strict=True)
    require(report.is_file() and destination.resolve() in report.parents, f"Profilbericht fehlt: {result!r}")

    run_cli(cli, *delete, "--expected-profile", current_snapshot)
    run_cli(cli, *show, status=66)
    listed = run_cli(cli, *store, "--list-profiles")["profiles"]
    require(listed == [], f"Der Profilspeicher enthält nach dem Löschen noch Profile: {listed!r}")


def verify_bound_profile(cli, root, source):
    store = ("--profiles-directory", root / "Bound")
    name = "Auswahl"
    identity = run_cli(cli, "--list-sheets", source)["sourceIdentity"]
    expected = root / "Auswahlquelle.json"
    write_snapshot(expected, identity)
    swapped = root / "Andere.xlsx"
    swapped.write_bytes(source.read_bytes())
    with zipfile.ZipFile(swapped, "a") as workbook:
        workbook.comment = b"changed"
    failure = run_cli(cli, *store, "--save-profile", name, "--profile-source", swapped,
                      "--expected-source", expected, "--sheets", "1", status=65)
    require("source changed" in failure["error"].lower(), f"Falsche Profildiagnose: {failure!r}")
    require(not run_cli(cli, *store, "--list-profiles")["profiles"], "Veraltete Auswahl wurde gespeichert.")
    run_cli(cli, *store, "--save-profile", name, "--profile-source", source, "--sheets", "1",
            "--expected-source", expected, "--ocr-language", "de,en", "--profile-local", "--output", root / "Lokales Ziel")
    show = (*store, "--show-profile", name, "--profile-local")
    before = run_cli(cli, *show)["profile"]
    require(before.get("documentBinding") and before.get("localTargets"), "Unvollständiges lokales Profil.")
    snapshot_file = root / "Gebunden.json"
    write_snapshot(snapshot_file, before)
    duplicate = (*store, "--profile", name, "--save-profile", "Kopie", "--expected-profile",
                 snapshot_file, "--profile-local", "--report")
    run_cli(cli, *duplicate)
    copied = run_cli(cli, *store, "--show-profile", "Kopie", "--profile-local")["profile"]
    require(copied["options"]["conversionReport"] and copied["name"] == "Kopie", "Falsche Profilkopie.")
    for field in ("documentBinding", "localTargets"):
        require(copied[field] == before[field], f"Beim Duplizieren ging {field} verloren.")
    run_cli(cli, *store, "--profile", name, "--save-profile", name, "--replace-profile", snapshot_file,
            "--profile-local", "--ocr-language=", "--report")
    after = run_cli(cli, *show)["profile"]
    for field in ("documentBinding", "localTargets"):
        require(after[field] == before[field], f"Beim Speichern ging {field} verloren.")
    require(after["options"]["ocrLanguages"] == [], "Die Sprachauswahl wurde nicht zurückgesetzt.")
    require(after["options"]["conversionReport"], "Die Profiländerung wurde nicht übernommen.")
    stale_export = root / "Veraltet.json"
    run_cli(cli, *store, "--profile", name, "--export-profile", stale_export, "--expected-profile",
            snapshot_file, "--profile-local", status=64)
    require(not stale_export.exists(), "Veralteter Profilstand wurde exportiert.")


def verify_preview(cli, root, png):
    folder = root / "Vorschau"
    child = folder / "Dokument"
    images = child / "Bilder"
    images.mkdir(parents=True)
    asset = images / "Grüße Bild.png"
    asset.write_bytes(png)
    outside = root / "Nicht freigegeben.png"
    outside.write_bytes(png)
    markdown = child / "text.md"
    markdown.write_text(
        "# Probe\n\n![A](Bilder/Gr%C3%BC%C3%9Fe%20Bild.png)\n\n![B](../../Nicht%20freigegeben.png)"
        "\n\n![C](https://example.invalid/blocked.png)\n", encoding="utf-8")
    request = root / "Vorschau.json"
    write_snapshot(request, dict(outputDirectory=str(folder), markdownFile=str(markdown),
                                 assets=[str(asset), str(outside)], language="de",
                                 expectedHash=hashlib.sha256(markdown.read_bytes()).hexdigest()))
    command = [cli, "--json", "render-preview", "--request", request]
    response = subprocess.run(command, timeout=30, check=True, capture_output=True)
    preview = json.loads(response.stdout)
    require(preview["ok"] and preview["matchesExpectedOutput"], "Der Vorschauhash fehlt.")
    require(len(preview["images"]) == 1, "Falsche Zuordnung der Bilder im Unterordner.")
    resource = preview["images"][0]
    require(Path(resource["path"]).samefile(asset) and resource["sha256"] == hashlib.sha256(png).hexdigest(),
            "Falsche Bilddaten in der Vorschau.")
    require(resource["url"].startswith("https://pmt.invalid/") and resource["url"] in preview["html"],
            "Das freigegebene Vorschaubild fehlt.")
    require('src="https://example.invalid/' not in preview["html"], "Entfernte Bildquelle im HTML.")


def verify_simultaneous_writes(cli, root, source):
    destination = root / "Konkurrenz"
    def attempt(_):
        return subprocess.run([cli, "--json", "--output", destination, source],
                              timeout=60, capture_output=True, check=False)

    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(attempt, range(4)))
    require(sorted(r.returncode for r in results) == [0, 73, 73, 73],
            f"Unerwartete Rückgabewerte bei Zielkonkurrenz: {[r.returncode for r in results]}")
    for result in results:
        response = json.loads(result.stdout)
        require(response["ok"] == (result.returncode == 0), "Widersprüchliche JSON-Antwort bei Konkurrenz.")
        if result.returncode == 0:
            verify_table(Path(response["markdownFile"]), CSV_ROWS)
    require(not list(root.glob(".poormans-text-*.tmp")), "Eine temporäre Ausgabe blieb stehen.")


def verify_expected_source(cli, root):
    source = root / "Geprüfte Quelle.csv"
    write_csv(source)
    original = source.read_bytes()
    inspected = run_cli(cli, "--source-map", "--output", root / "Quellprüfung", source)
    identity = inspected["sourceIdentity"]
    require(identity["byteCount"] == len(original), f"Falsche Quellidentität: {identity!r}")
    identity_path = root / "Quellidentität.json"
    write_snapshot(identity_path, identity)
    snapshot_bytes = identity_path.read_bytes()

    destination = root / "Ausgabe geprüfte Quelle"
    result = run_cli(cli, "--expected-source", identity_path, "--output", destination, source)
    verify_table(Path(result["markdownFile"]), CSV_ROWS)
    require(source.read_bytes() == original, "Erfolgreiche Quellprüfung hat die Quelle verändert.")

    # Die Änderung lässt die Dateigröße gleich, damit die Inhaltsprüfung entscheidend ist.
    changed = original.replace(b"KopfA", b"KopfX")
    require(original != changed and len(original) == len(changed), "Ungültige Variante der Testquelle.")
    source.write_bytes(changed)
    stale_destination = root / "Ausgabe veraltete Quelle"
    failure = run_cli(
        cli, "--expected-source", identity_path, "--output", stale_destination, source, status=65,
    )
    require("source changed" in failure["error"].lower(), f"Falsche Quelldiagnose: {failure!r}")
    require(not stale_destination.exists(), "Die veraltete Quellidentität hat Ausgabe veröffentlicht.")
    require(source.read_bytes() == changed, "Abgelehnte Quellprüfung hat die Quelle verändert.")
    require(identity_path.read_bytes() == snapshot_bytes, "Die Quellprüfung hat den Snapshot verändert.")


def verify_retry(cli, root):
    source = root / "Stapel"
    nested = source / "Teil" / "Weiter"
    nested.mkdir(parents=True)
    target = nested / "Tabelle.csv"
    write_csv(target)
    write_csv(source / "Andere.csv")
    snapshot_file = root / "Wiederholung.json"
    write_snapshot(snapshot_file, [str(target)])
    for direct in (True, False):
        destination = root / ("Direkt" if direct else "Gespiegelt")
        inputs = [target, source] if direct else [source]
        result = run_cli(cli, "--retry-inputs", snapshot_file, "--output", destination, *inputs)
        require(len(result["results"]) == 1, "Wiederholung hat weitere Eingaben bearbeitet.")
        expected = destination if direct else destination / "Teil" / "Weiter"
        markdown = Path(result["results"][0]["markdownFile"])
        require(markdown.parent.parent == expected, f"Falsches Ziel bei Wiederholung: {markdown}")
        verify_table(markdown, CSV_ROWS)


def verify_windows_paths(cli, root, source):
    folder = root / "Unterschiedliche Namen"
    folder.mkdir()
    names = ("İ.csv", "i\u0307.csv", "\u0301datei.csv", "datei.csv")
    for index, name in enumerate(names):
        (folder / name).write_bytes(f"Name,Value\nZeile,Marker{index}\n".encode())
    before = snapshot(folder)
    entries = run_cli(cli, "--output", root / "Zeichen", folder)["results"]
    require(len(entries) == len(names), "Beim Ordnerimport ging ein Dateiname verloren.")
    for entry in entries:
        index = names.index(Path(entry["input"]).name)
        require(f"Marker{index}" in Path(entry["markdownFile"]).read_text(encoding="utf-8"), "Falsche Quelle gelesen.")
    require(snapshot(folder) == before, "Der Unicode-Test veränderte die Quelle.")
    long_root = root.joinpath(*("Langer Name " + str(number) + " ä東京" * 4 for number in range(13)))
    # Python soll auch bei deaktiviertem LongPathsEnabled das Fixture anlegen
    # und entfernen können. Die CLI bekommt weiterhin einen normalen Laufwerkspfad.
    def extended(path):
        return Path("\\\\?\\" + str(path))

    try:
        extended(long_root).mkdir(parents=True)
        long_input = long_root / "Zeichen.csv"
        write_csv(extended(long_input))
        require(len(str(long_input)) > 300, "Das Testverzeichnis ist zu kurz.")
        destination = long_root / "Ergebnis"
        payload = run_cli(cli, "--output", destination, long_input)
        markdown = Path(payload["markdownFile"])
        require(markdown.parent == destination and not payload["assets"], payload)
        verify_table(extended(markdown), CSV_ROWS)
        require(extended(long_input).read_bytes() == source.read_bytes(), "Lange Quelle wurde geändert.")
    finally:
        branch = extended(root / long_root.relative_to(root).parts[0])
        if branch.exists():
            shutil.rmtree(branch)
    before = snapshot(root)
    for reserved in ("NUL", "COM1.txt"):
        run_cli(cli, "--output", root / reserved, source, status=None)
        require(snapshot(root) == before, f"Der reservierte Pfad {reserved} hat Dateien verändert.")

    target = root / "junction-target"
    target.mkdir()
    (target / "keep.txt").write_bytes(b"KEEP JUNCTION\r\n")
    junction = root / "junction"
    result = subprocess.run(
        ["cmd.exe", "/d", "/c", "mklink", "/J", junction.name, target.name],
        cwd=root, capture_output=True, timeout=30, check=False,
    )
    require(result.returncode == 0, f"Junction konnte nicht erstellt werden: {result.stderr!r}")
    try:
        require(
            junction.lstat().st_reparse_tag == stat.IO_REPARSE_TAG_MOUNT_POINT
            and junction.samefile(target),
            "Das Testziel ist keine Junction zum erwarteten Verzeichnis.",
        )
        before = snapshot(target)
        for destination in (junction, junction / "child"):
            outside_target = set(root.iterdir())
            run_cli(cli, "--output", destination, source, status=None)
            require(junction.samefile(target), "Das Ausgabeziel hat die Junction verändert.")
            require(snapshot(target) == before, "Das Ausgabeziel hat das Junction-Ziel verändert.")
            require(set(root.iterdir()) == outside_target, "Unerwartete Ausgabe neben der Junction.")
    finally:
        if junction.exists():
            junction.rmdir()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path, help="Pfad zur gebauten poormans-text CLI")
    arguments = parser.parse_args()
    cli = arguments.cli.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="pmt-cli-") as directory:
        root = Path(directory).resolve()
        source_dir = root / "Quellen 東京"
        source_dir.mkdir()
        csv_file = source_dir / "Grüße.csv"
        xlsx_file = source_dir / "Arbeitsmappe.xlsx"
        docx_file = source_dir / "Text mit Bild.docx"
        png = image_bytes()
        write_csv(csv_file)
        write_xlsx(xlsx_file)
        write_docx(docx_file, png)
        original_sources = snapshot(source_dir)

        verify_formats(cli)
        csv_destination = root / "CSV Ergebnis"
        for source, destination, rows in (
            (csv_file, csv_destination, CSV_ROWS),
            (xlsx_file, root / "XLSX Ergebnis", XLSX_ROWS),
        ):
            markdown, assets = convert(cli, source, destination)
            require(not assets, f"Unerwartete Assets für {source}: {assets!r}")
            verify_table(markdown, rows)
        markdown, assets = convert(cli, docx_file, root / "DOCX Ergebnis")
        verify_document(markdown, assets, png)
        verify_encodings(cli, root, xlsx_file)
        verify_collision(cli, csv_file, csv_destination)
        verify_profiles(cli, root, csv_file)
        verify_bound_profile(cli, root, xlsx_file)
        verify_simultaneous_writes(cli, root, csv_file)
        verify_preview(cli, root, png)
        verify_expected_source(cli, root)
        verify_retry(cli, root)
        if os.name == "nt":
            verify_windows_paths(cli, root, csv_file)
        require(snapshot(source_dir) == original_sources, "Der Quellordner wurde verändert.")

    platform_checks = ", reservierte Pfade und Junction" if os.name == "nt" else ""
    print(
        "Formatkatalog, CSV, XLSX, DOCX, Mail, Zeichensätze, Zielkonkurrenz, Profile, Vorschau und Quellidentität geprüft"
        f"{platform_checks}."
    )


if __name__ == "__main__":
    main()
