#!/usr/bin/env python3
"""Erzeugt einen echten Scan ohne Textschicht und prüft beide lokalen OCR-Wege."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from verify_options import inspect
from verify_receipts import pdf_objects
from verify_formats import require


def scan(jpeg):
    command = b"q 540 0 0 216 0 0 cm /Scan Do Q"
    return pdf_objects([
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 540 216] "
        b"/Resources << /XObject << /Scan 4 0 R >> >> /Contents 5 0 R >>",
        b"<< /Type /XObject /Subtype /Image /Width 1500 /Height 600 /ColorSpace /DeviceRGB "
        b"/BitsPerComponent 8 /Filter /DCTDecode /Length " + str(len(jpeg)).encode()
        + b" >>\nstream\n" + jpeg + b"\nendstream",
        b"<< /Length " + str(len(command)).encode() + b" >>\nstream\n" + command + b"\nendstream",
    ])


def verify(cli, root):
    image = root / "scan.jpg"
    document = root / "scan.pdf"
    # Die Bilddaten entstehen unabhängig vom Konverter und von PDFium.
    subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", r"""
        $ErrorActionPreference='Stop'
        Add-Type -AssemblyName System.Drawing
        $bmp=[Drawing.Bitmap]::new(1500,600)
        $g=[Drawing.Graphics]::FromImage($bmp)
        $font=[Drawing.Font]::new('Arial',50)
        $g.Clear([Drawing.Color]::White)
        $g.TextRenderingHint='AntiAliasGridFit'
        $g.DrawString('Invoice Number 74283',$font,[Drawing.Brushes]::Black,80,100)
        $g.DrawString('Payment London 39165',$font,[Drawing.Brushes]::Black,80,270)
        $bmp.Save((Join-Path $PWD 'scan.jpg'),[Drawing.Imaging.ImageFormat]::Jpeg)
        $font.Dispose()
        $g.Dispose()
        $bmp.Dispose()
    """], cwd=root, check=True, timeout=30)
    document.write_bytes(scan(image.read_bytes()))
    for item, flag, enabled in ((image, "--image-ocr", "on"), (document, "--pdf-ocr", "always")):
        original = hashlib.sha256(item.read_bytes()).digest()
        for method in ("standard", "structured"):
            out = root / (item.suffix[1:] + "-" + method)
            result = inspect(cli, flag, enabled, "--ocr-language", "en", "--ocr-method", method,
                             "--output", out, "--", item)
            text = Path(result["markdownFile"]).read_text(encoding="utf-8")
            for marker in ("Invoice", "74283", "Payment", "39165"):
                require(text.count(marker) == 1, (flag, method, marker, text[:400]))
            require(hashlib.sha256(item.read_bytes()).digest() == original, "Quelle verändert")
            print(item.suffix, method, "OK", flush=True)
    off = inspect(cli, "--image-ocr", "off", "--output", root / "off", "--", image)
    require("74283" not in Path(off["markdownFile"]).read_text(encoding="utf-8"), "OCR trotz off")
    require(any(Path(asset).read_bytes() == image.read_bytes() for asset in off["assets"]), "JPEG verändert")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    with tempfile.TemporaryDirectory(prefix="pmt-ocr-") as tmp:
        verify(parser.parse_args().cli.resolve(strict=True), Path(tmp))
