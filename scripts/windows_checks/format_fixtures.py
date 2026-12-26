"""Erzeugt kleine Offline-Testdokumente für verify_formats.py."""

from email.message import EmailMessage
from email.policy import SMTP
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys
import zipfile


OFFICE = "urn:oasis:names:tc:opendocument:xmlns:office:1.0"
TEXT = "urn:oasis:names:tc:opendocument:xmlns:text:1.0"
DRAW = "urn:oasis:names:tc:opendocument:xmlns:drawing:1.0"
XLINK = "http://www.w3.org/1999/xlink"
OPENXML = "http://schemas.openxmlformats.org"
RELATIONSHIPS = f"{OPENXML}/officeDocument/2006/relationships"


def package(path, parts, mimetype=None):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
        if mimetype:
            archive.writestr("mimetype", mimetype, compress_type=zipfile.ZIP_STORED)
        for name, data in parts.items():
            archive.writestr(name, data)


def open_document(path, kind, body):
    mimetype = f"application/vnd.oasis.opendocument.{kind}"
    manifest_ns = "urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"
    package(path, {
        "META-INF/manifest.xml": (
            f'<manifest:manifest xmlns:manifest="{manifest_ns}" manifest:version="1.2">'
            f'<manifest:file-entry manifest:full-path="/" manifest:media-type="{mimetype}"/>'
            '<manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>'
            '</manifest:manifest>'
        ),
        "content.xml": (
            f'<office:document-content xmlns:office="{OFFICE}" xmlns:text="{TEXT}" '
            f'xmlns:draw="{DRAW}" xmlns:xlink="{XLINK}" office:version="1.2">'
            f"<office:body>{body}</office:body></office:document-content>"
        ),
    }, mimetype)


def powerpoint(path):
    presentation = f"{OPENXML}/presentationml/2006/main"
    drawing = f"{OPENXML}/drawingml/2006/main"
    relationship_xml = f"{OPENXML}/package/2006/relationships"
    main_type = "application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"
    slide_type = "application/vnd.openxmlformats-officedocument.presentationml.slide+xml"
    parts = {
        "[Content_Types].xml": (
            f'<Types xmlns="{OPENXML}/package/2006/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            f'<Override PartName="/ppt/presentation.xml" ContentType="{main_type}"/>'
            f'<Override PartName="/ppt/slides/slide1.xml" ContentType="{slide_type}"/>'
            f'<Override PartName="/ppt/slides/slide10.xml" ContentType="{slide_type}"/></Types>'
        ),
        "_rels/.rels": (
            f'<Relationships xmlns="{relationship_xml}">'
            f'<Relationship Id="rId1" Type="{RELATIONSHIPS}/officeDocument" Target="ppt/presentation.xml"/>'
            '</Relationships>'
        ),
        "ppt/presentation.xml": (
            f'<p:presentation xmlns:p="{presentation}" xmlns:r="{RELATIONSHIPS}">'
            '<p:sldIdLst><p:sldId id="256" r:id="rId2"/><p:sldId id="257" r:id="rId1"/>'
            '</p:sldIdLst><p:sldSz cx="9144000" cy="6858000"/><p:notesSz cx="6858000" cy="9144000"/>'
            '</p:presentation>'
        ),
        "ppt/_rels/presentation.xml.rels": (
            f'<Relationships xmlns="{relationship_xml}">'
            f'<Relationship Id="rId1" Type="{RELATIONSHIPS}/slide" Target="slides/slide1.xml"/>'
            f'<Relationship Id="rId2" Type="{RELATIONSHIPS}/slide" Target="slides/slide10.xml"/>'
            '</Relationships>'
        ),
    }
    # Die Präsentationsreihenfolge ist absichtlich verschieden von der Dateinamenreihenfolge.
    for name, token in [("slide10", "SLIDEONETOKEN"), ("slide1", "SLIDETWOTOKEN")]:
        parts[f"ppt/slides/{name}.xml"] = (
            f'<p:sld xmlns:p="{presentation}" xmlns:a="{drawing}"><p:cSld><p:spTree>'
            '<p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>'
            '<p:sp><p:nvSpPr><p:cNvPr id="2" name="Text"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>'
            '<p:spPr/><p:txBody><a:bodyPr/><a:lstStyle/>'
            f'<a:p><a:r><a:t>{token}</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>'
        )
    package(path, parts)


def epub(path, png):
    xhtml = "http://www.w3.org/1999/xhtml"
    package(path, {
        "META-INF/container.xml": (
            '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
            '<rootfiles><rootfile full-path="Book/content.opf" '
            'media-type="application/oebps-package+xml"/></rootfiles></container>'
        ),
        "Book/content.opf": (
            '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">'
            '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
            '<dc:identifier id="bookid">urn:example:pmt-format-check</dc:identifier>'
            '<dc:title>Fixture Book</dc:title><dc:language>en</dc:language>'
            '<meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>'
            '<manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
            '<item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/>'
            '<item id="image" href="fixture.png" media-type="image/png"/></manifest>'
            '<spine><itemref idref="chapter"/></spine></package>'
        ),
        "Book/nav.xhtml": (
            f'<html xmlns="{xhtml}" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head>'
            '<body><nav epub:type="toc"><ol><li><a href="chapter.xhtml">Fixture chapter</a></li></ol>'
            '</nav></body></html>'
        ),
        "Book/chapter.xhtml": (
            f'<html xmlns="{xhtml}"><head><title>Fixture chapter</title></head>'
            '<body><h1>EPUBCHAPTERTOKEN</h1><p>EPUBBODYTOKEN Grüße</p>'
            '<p><img alt="Fixture image" src="fixture.png"/></p></body></html>'
        ),
        "Book/fixture.png": png,
    }, "application/epub+zip")


def pdf(path):
    # Die Offsets werden aus den erzeugten PDF-Bytes berechnet. Text ist ohne OCR lesbar.
    stream = (
        b"BT /F1 14 Tf 50 700 Td (PDF First Content Marker) Tj "
        b"0 -22 Td (PDF Second Content Marker) Tj ET\n"
    )
    objects = (
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
        b"/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        f"<< /Length {len(stream)} >>\nstream\n".encode() + stream + b"endstream",
    )
    body = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets = []
    for number, content in enumerate(objects, 1):
        offsets.append(len(body))
        body.extend(f"{number} 0 obj\n".encode() + content + b"\nendobj\n")
    startxref = len(body)
    body.extend(f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode())
    body.extend("".join(f"{offset:010d} 00000 n \n" for offset in offsets).encode())
    body.extend(f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{startxref}\n%%EOF\n".encode())
    path.write_bytes(body)


def outlook_message(path):
    # CFB v3 mit genau vier regulären Sektoren: Verzeichnis, FAT, MiniFAT und Mini-Stream.
    free, end, fat_sector = 0xFFFFFFFF, 0xFFFFFFFE, 0xFFFFFFFD
    root_values = {
        0x001A001F: "IPM.Note".encode("utf-16le"),
        0x1000001F: "MSGBODYTOKEN Grüße 東京".encode("utf-16le"),
    }
    properties = bytes(32) + b"".join(
        struct.pack("<IIII", tag, 6, len(value) + 2, 0) for tag, value in root_values.items()
    )
    header = bytearray(512)
    header[:8] = bytes.fromhex("D0CF11E0A1B11AE1")
    struct.pack_into("<5H", header, 24, 0x3E, 3, 0xFFFE, 9, 6)
    struct.pack_into("<9I", header, 40, 0, 1, 0, 0, 4096, 2, 1, end, 0)
    struct.pack_into("<109I", header, 76, 1, *([free] * 108))

    def entry(name, kind, color, start, size, left=free, right=free, child=free):
        data = bytearray(128)
        encoded = (name + "\0").encode("utf-16le")
        data[:len(encoded)] = encoded
        struct.pack_into("<HBBIII", data, 64, len(encoded), kind, color, left, right, child)
        struct.pack_into("<IQ", data, 116, start, size)
        return data

    streams = [properties, *root_values.values()]
    # CFB sortiert zuerst nach Namenslänge. Der mittlere Stream bildet den Baumwurzelknoten.
    directory = (
        entry("Root Entry", 5, 1, 3, 3 * 64, child=3)
        + entry("__properties_version1.0", 2, 0, 0, len(streams[0]))
        + entry("__substg1.0_001A001F", 2, 0, 1, len(streams[1]))
        + entry("__substg1.0_1000001F", 2, 1, 2, len(streams[2]), left=2, right=1)
    )
    fat = struct.pack("<128I", end, fat_sector, end, end, *([free] * 124))
    mini_fat = struct.pack("<128I", end, end, end, *([free] * 125))
    mini_stream = b"".join(stream.ljust(64, b"\0") for stream in streams).ljust(512, b"\0")
    path.write_bytes(header + directory + fat + mini_fat + mini_stream)


def email_bytes(body, attachment=None):
    message = EmailMessage(policy=SMTP)
    message["From"] = "Example Sender <sender@example.invalid>"
    message["To"] = "Example Recipient <recipient@example.invalid>"
    message["Subject"] = "Fixture message"
    message.set_content(body)
    if attachment:
        message.add_attachment(attachment, maintype="image", subtype="png", filename="fixture.png")
    return message.as_bytes()


def generate(root):
    repo = Path(__file__).resolve().parents[2]
    fixtures = repo / "Tests/PoorMansTextCoreTests/Fixtures"
    # Der Linux-Fixture-Generator schreibt relativ zu seiner eigenen Datei.
    generator = root.parent / "linux_fixture_generator.py"
    shutil.copyfile(repo / "scripts/linux_checks/product/fixtures.py", generator)
    subprocess.run([sys.executable, "-X", "utf8", str(generator)], check=True, timeout=30)
    for family, name in [
        ("csv", "table.csv"), ("xlsx", "table.xlsx"), ("rtf", "encoding.rtf"), ("ipynb", "notebook.ipynb")
    ]:
        shutil.copyfile(generator.parent / "fixtures" / name, root / family / name)

    for family, source in {
        "doc": "WordProcessing/libreoffice.doc",
        "docx": "WordProcessing/pandoc.docx",
        "odt": "WordProcessing/pandoc.odt",
        "ods": "Spreadsheets/multisheet.ods",
        "xls": "Spreadsheets/not-word.xls",
        "html": "WordProcessing/source.html",
        "image": "WordProcessing/fixture.png",
    }.items():
        shutil.copyfile(fixtures / source, root / family / Path(source).name)

    png = (root / "image/fixture.png").read_bytes()
    (root / "html/fixture.png").write_bytes(png)
    rich_package = root / "rtfd/sample.rtfd"
    rich_package.mkdir()
    (rich_package / "local.png").write_bytes(png)
    (rich_package / "TXT.rtf").write_bytes(
        rb"{\rtf1\ansi BEFORETOKEN {\NeXTGraphic local.png \width16 \height12} AFTERTOKEN}"
    )
    open_document(
        root / "odm/sample.odm", "text-master",
        '<office:text><text:p>ODMINTROTOKEN Grüße</text:p>'
        '<text:section text:name="Local Chapter">'
        '<text:section-source xlink:href="chapter.odt" xlink:type="simple"/>'
        '</text:section></office:text>',
    )
    shutil.copyfile(fixtures / "WordProcessing/pandoc.odt", root / "odm/chapter.odt")
    open_document(
        root / "odp/sample.odp", "presentation",
        '<office:presentation><draw:page draw:name="A"><draw:frame><draw:text-box>'
        '<text:p>ODPFIRSTTOKEN</text:p></draw:text-box></draw:frame></draw:page>'
        '<draw:page draw:name="B"><draw:frame><draw:text-box><text:p>ODPSECONDTOKEN</text:p>'
        '</draw:text-box></draw:frame></draw:page></office:presentation>',
    )
    powerpoint(root / "pptx/sample.pptx")
    epub(root / "epub/sample.epub", png)
    pdf(root / "pdf/sample.pdf")
    outlook_message(root / "msg/sample.msg")

    # Der Archivinhalt nutzt ausschließlich die eingebettete Subressource.
    web_url = "https://example.invalid/"
    (root / "webarchive/sample.webarchive").write_bytes(plistlib.dumps({
        "WebMainResource": {
            "WebResourceData": (
                b'<html><head><title>Web archive</title></head><body><p>WEBARCHIVETOKEN</p>'
                b'<p><img src="fixture.png" alt="Archive image"></p></body></html>'
            ),
            "WebResourceMIMEType": "text/html",
            "WebResourceURL": web_url + "page.html",
            "WebResourceTextEncodingName": "UTF-8",
        },
        "WebSubresources": [{
            "WebResourceData": png,
            "WebResourceMIMEType": "image/png",
            "WebResourceURL": web_url + "fixture.png",
        }],
    }, fmt=plistlib.FMT_BINARY))

    (root / "eml/sample.eml").write_bytes(email_bytes("EMLBODYTOKEN Grüße", png))
    mbox = b""
    for date, body in (("Thu Jan  1", "MAILONETOKEN café"), ("Fri Jan  2", "MAILTWOTOKEN")):
        envelope = f"From sender@example.invalid {date} 00:00:00 2026\n".encode()
        mbox += envelope + email_bytes(body).replace(b"\r\n", b"\n") + b"\n"
    (root / "mbox/sample.mbox").write_bytes(mbox)

    texts = {
        "latex/sample.tex": (
            r"\documentclass{article}\begin{document}\section{LATEXHEADTOKEN}"
            r"\textbf{LATEXBODYTOKEN}\end{document}"
        ),
        "docbook/sample.dbk": (
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<article xmlns="http://docbook.org/ns/docbook" version="5.0"><title>Document</title>'
            '<section><title>DOCBOOKHEADTOKEN</title><para>DOCBOOKBODYTOKEN</para></section></article>'
        ),
        "org/sample.org": "* ORGHEADTOKEN\n\nORGBODYTOKEN\n",
        "mediawiki/sample.wiki": "== WIKIHEADTOKEN ==\n\n'''WIKIBODYTOKEN'''\n",
        "textile/sample.textile": "h1. TEXTILEHEADTOKEN\n\n*TEXTILEBODYTOKEN*\n",
        "rst/sample.rst": "RSTHEADTOKEN\n============\n\n**RSTBODYTOKEN**\n",
        "fb2/sample.fb2": (
            '<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">'
            '<description><title-info><genre>nonf_publicism</genre>'
            '<author><nickname>Fixture Author</nickname></author>'
            '<book-title>Fixture book</book-title><lang>en</lang></title-info>'
            '<document-info><author><nickname>Fixture Author</nickname></author>'
            '<date>2026-01-01</date><id>pmt-format-fixture</id><version>1.0</version></document-info>'
            '</description><body><section><title><p>FBHEADTOKEN</p></title>'
            '<p>FBBODYTOKEN</p></section></body></FictionBook>'
        ),
        "enex/sample.enex": (
            '<?xml version="1.0" encoding="UTF-8"?><en-export>'
            '<note><title>Note one</title><content><![CDATA[<?xml version="1.0" encoding="UTF-8"?>'
            '<en-note><p>NOTEONETOKEN Grüße</p></en-note>]]></content><created>20260101T000000Z</created></note>'
            '<note><title>Note two</title><content><![CDATA[<?xml version="1.0" encoding="UTF-8"?>'
            '<en-note><p>NOTETWOTOKEN</p></en-note>]]></content><created>20260102T000000Z</created></note>'
            '</en-export>'
        ),
    }
    for relative, content in texts.items():
        (root / relative).write_bytes(content.encode("utf-8"))
