#!/usr/bin/env python3
"""Prüft PDF-Verweise mit einem lokal erzeugten Dokument und der echten CLI."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from verify_receipts import check, pdf_objects


UNIQUE = "https://example.invalid/unique"
REPEATED = "https://example.invalid/repeated"
OVERLAP_FIRST = "https://example.invalid/first"
OVERLAP_SECOND = "mailto:second@example.invalid"
UNSAFE = "javascript:fixture"


def link(rectangle, target, quads=""):
    quad_points = f"/QuadPoints [{quads}] " if quads else ""
    return (
        f"<< /Type /Annot /Subtype /Link /Rect [{rectangle}] {quad_points}"
        f"/Border [0 0 0] /A << /S /URI /URI ({target}) >> >>"
    ).encode("ascii")


def fixture(rotated=False):
    # Courier mit 10 pt rückt pro Zeichen um 6 pt vor. Die Rechtecke
    # umfassen nur die markierten Wörter. Beim Paar überlappt das Wort Beta.
    stream = (
        b"BT /F1 10 Tf 48 420 Td (Start Unique end.) Tj\n"
        b"0 -26 Td (First Repeat remains.) Tj\n"
        b"0 -26 Td (Second Repeat remains.) Tj\n"
        b"0 -26 Td (Overlap Alpha Beta Gamma end.) Tj\n"
        b"0 -26 Td (Before Unsafe after.) Tj ET"
    )
    geometry = b"/CropBox [12 20 348 460] /Rotate 90 " if rotated else b""
    return pdf_objects([
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        (
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 360 480] "
            + geometry + b"/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R "
            b"/Annots [6 0 R 7 0 R 8 0 R 9 0 R 10 0 R] >>"
        ),
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>",
        f"<< /Length {len(stream)} >>\nstream\n".encode("ascii") + stream + b"\nendstream",
        # Bei der gedrehten Variante umfasst das Rechteck den ganzen Satz,
        # aber nur das Viereck über „Unique“ gehört zum Link.
        link("48 415 156 432", UNIQUE, "85 430 119 430 85 417 119 417")
        if rotated else link("85 417 119 430", UNIQUE),
        link("85 391 119 404", REPEATED),
        link("97 339 155 352", OVERLAP_FIRST),
        link("133 339 191 352", OVERLAP_SECOND),
        link("91 313 125 326", UNSAFE),
    ])


def verify(cli, root, layout, rotated):
    source = root / "links.pdf"
    original = fixture(rotated)
    source.write_bytes(original)
    output = root / "markdown"
    result = subprocess.run(
        [cli, "--json", "--report", "--pdf-ocr", "off", "--pdf-layout", layout, "--output", output, source],
        capture_output=True,
        timeout=120,
    )
    check(source.read_bytes() == original, "PDF-Quelle verändert")
    check(result.returncode == 0, (result.returncode, result.stderr[:1024], result.stdout[:1024]))
    response = json.loads(result.stdout)
    check(response["ok"], response)
    markdown = Path(response["markdownFile"]).read_text(encoding="utf-8")
    page, heading, annotations = markdown.partition("### Annotations")
    check(heading, markdown)
    check('<a id="pmt-pdf-page-1"></a>' in page, page)
    visible = " ".join(page.split())
    expected = [
        f"Start [Unique]({UNIQUE}) end.",
        "First Repeat remains.",
        "Second Repeat remains.",
        "Overlap Alpha Beta Gamma end.",
        "Before Unsafe after.",
    ]
    for passage in expected:
        check(visible.count(passage) == 1, (passage, markdown))
    check(visible.count("Repeat") == 2, markdown)

    links = re.compile(r"\[([^\]\n]+)\]\(([^)\s]+)\)")
    check(links.findall(page) == [("Unique", UNIQUE)], markdown)
    fallback = links.findall(annotations)
    check(sorted(target for _, target in fallback) == sorted([
        REPEATED, OVERLAP_FIRST, OVERLAP_SECOND,
    ]), markdown)
    check(len(set(label for label, _ in fallback)) == 3, markdown)
    check(all(label.startswith("Link annotation ") for label, _ in fallback), markdown)
    # PDFKit maskiert den URI, PDFium kann ihn im eingerückten Codeblock ausgeben.
    escaped = UNSAFE.replace(":", r"\:")
    fields = [line.rstrip() for line in annotations.splitlines()]
    passive_forms = [
        rf"Link target (source, inactive)\: {escaped}",
        f"    Link target (source, inactive): {UNSAFE}",
    ]
    check(sum(fields.count(form) for form in passive_forms) == 1, markdown)
    check(markdown.count(escaped) + markdown.count(UNSAFE) == 1, markdown)

    report = json.loads(Path(response["reportFile"]).read_bytes())
    check(report["sourceMappings"] == response["sourceMappings"], "Abweichende Quellbezüge")
    raw = Path(response["markdownFile"]).read_bytes()
    references = {}
    for mapping in report["sourceMappings"]:
        origin = mapping["source"]
        if "note" in origin:
            check(origin["page"] == 1 and origin["note"] not in references, mapping)
            span = mapping["output"]
            start = span["utf8Offset"]
            end = start + span["utf8Length"]
            check(0 <= start < end <= len(raw), span)
            references[origin["note"]] = raw[start:end].decode("utf-8")
    check(len(references) == 5, references)
    check(references["Annotation 1"] == f"[Unique]({UNIQUE})", references)
    for index, excerpt in enumerate(["Repeat", "Alpha Beta", "Beta Gamma", "Unsafe"], 2):
        annotation = references[f"Annotation {index}"].replace(r"\:", ":")
        check(f"#### Annotation {index}\n" in annotation and f"Source excerpt: {excerpt}" in annotation, annotation)

    codes = [item["code"] for item in response.get("diagnostics", [])]
    for code, count in [
        ("pdf.linkPreserved", 1),
        ("pdf.linkTextUnavailable", 3),
        ("pdf.linkUnsafe", 1),
    ]:
        check(codes.count(code) == count, (code, codes))
    return dict(layout=layout, rotated=rotated, inline=1, fallback=3, inactive=1, mappings=5, sourceUnchanged=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    args = parser.parse_args()
    cli = args.cli.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="pmt-pdf-links-") as work:
        cases = []
        for layout in ("auto", "legacy"):
            for rotated in (False, True):
                root = Path(work) / (layout + ("-rotated" if rotated else ""))
                root.mkdir()
                cases.append(verify(cli, root, layout, rotated))
        print(json.dumps(dict(pdfLinks=cases)))


if __name__ == "__main__":
    main()
