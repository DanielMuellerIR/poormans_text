#!/usr/bin/env python3
"""Prüft Masken unabhängig mit vier PDF-Drehungen, Seitenversatz und UserUnit."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid


def receipt(rotation, unit):
    stream = b"BT /F1 14 Tf 60 300 Td (AB12345) Tj 0 -120 Td (OTHER999) Tj ET"
    return pdf_page(rotation, unit, stream)


def pdf_page(rotation, unit, stream):
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        (f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 500] /CropBox [10 15 290 485] "
         f"/Rotate {rotation} /UserUnit {unit} /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>").encode(),
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
        f"<< /Length {len(stream)} >>\nstream\n".encode() + stream + b"\nendstream",
    ]
    return pdf_objects(objects)


def pdf_objects(objects):
    content = bytearray(b"%PDF-1.7\n")
    offsets = []
    for index, obj in enumerate(objects, 1):
        offsets.append(len(content))
        content.extend(f"{index} 0 obj\n".encode() + obj + b"\nendobj\n")
    xref = len(content)
    content.extend(f"xref\n0 {len(objects)+1}\n0000000000 65535 f \n".encode())
    for offset in offsets:
        content.extend(f"{offset:010d} 00000 n \n".encode())
    content.extend(f"trailer\n<< /Size {len(objects)+1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode())
    return bytes(content)


def check(condition, message):
    if not condition:
        raise AssertionError(message)


def invoke(cli, *args, status=0):
    run = subprocess.run([cli, *args], capture_output=True, timeout=120)
    check(run.returncode == status, (run.returncode, run.stderr[:512], run.stdout[:512]))
    return json.loads(run.stdout)


def verify_result(result):
    check(result["data"] == {"Number": "AB12345"} and result["needsReview"] is False, result)
    sources = result["sources"]["Number"]
    check(len(sources) == 1 and sources[0]["page"] == 0 and sources[0]["origin"] == "embeddedText", result)
    check(result["partner"] == "Vendor" and result["documentType"] == "Invoice", result)


def verify(cli, root, angle, unit):
    name = f"receipt-{angle}"
    source = root / (name + ".pdf")
    source_bytes = receipt(angle, unit)
    source.write_bytes(source_bytes)
    scale = unit * 25.4 / 72
    rectangle = {key: value * scale for key, value in dict(x=50, y=290, width=100, height=35).items()}
    region = dict(page=0, rectangle=rectangle)
    field = dict(id=str(uuid.UUID(int=3)), name="Number", rule=dict(region=region))
    mask = dict(version=1, partner="Vendor", documentType="Invoice", fields=[field])
    mask_file = root / (name + "-mask.json")
    mask_bytes = json.dumps(mask).encode()
    mask_file.write_bytes(mask_bytes)
    parameters = ("extract", "--mask", mask_file, "--output-dir", root, "--format", "json", source)
    summary = invoke(cli, *parameters)
    check(len(summary["items"]) == 1 and summary["items"][0]["status"] == "success", summary)
    result = root / (source.name + ".json")
    before = result.read_bytes()
    verify_result(json.loads(before))
    again = invoke(cli, *parameters, status=1)
    check(again["items"][0]["status"] == "failed" and result.read_bytes() == before, again)

    if sys.platform == "win32":
        def editor(action, **fields):
            request = root / (name + "-request.json")
            request.write_text(json.dumps(dict(action=action, source=str(source), **fields)), encoding="utf-8")
            return invoke(cli, "--json", "receipt-editor", "--request", request)

        inspected = editor("inspect", mask=mask, page=0)
        verify_result(inspected["result"])
        page = inspected["pages"][0]
        check(page["rotation"] == angle, page)
        check(abs(page["bounds"]["width"] - 280 * scale) < 0.02, page)
        identity = inspected["sourceIdentity"]
        check(identity["sha256"] == hashlib.sha256(source_bytes).hexdigest(), identity)
        preview = inspected["preview"]
        check((preview["width"] > preview["height"]) == (angle in (90, 270)), "Vorschaudrehung")
        corrections = {field["id"]: "CORRECTED"}
        corrected = editor("evaluate", mask=mask, sourceIdentity=identity, corrections=corrections)
        check(corrected["result"]["data"]["Number"] == "CORRECTED", corrected)
        export = root / (name + "-corrected.json")
        editor("export", mask=mask, sourceIdentity=identity, corrections=corrections, path=str(export))
        check(json.loads(export.read_bytes())["data"]["Number"] == "CORRECTED", "Korrektur fehlt")
        verify_result(editor("evaluate", mask=mask, sourceIdentity=identity)["result"])

    check(source.read_bytes() == source_bytes and mask_file.read_bytes() == mask_bytes, "Quelldaten verändert")
    return dict(rotation=angle, userUnit=unit, value="AB12345")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="pmt-receipts-") as work:
        cases = [verify(args.cli.resolve(strict=True), Path(work), angle, unit)
                 for angle, unit in [(0, 1), (90, 2), (180, 1), (270, 2)]]
        print(json.dumps(dict(extract=cases, editor=sys.platform == "win32")))


if __name__ == "__main__":
    main()
