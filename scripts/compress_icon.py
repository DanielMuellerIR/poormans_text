#!/usr/bin/env python3
"""Komprimiert die PNG-Einträge einer von iconutil erzeugten ICNS-Datei."""

import functools
from pathlib import Path
import struct
import sys
import zlib


MAX_SCANLINE_BYTES = 16 * 1024 * 1024
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


def png_chunks(png):
    offset = len(PNG_SIGNATURE)
    while offset < len(png):
        if len(png) - offset < 12:
            raise ValueError("Unvollständiger PNG-Block.")
        length, kind = struct.unpack_from(">I4s", png, offset)
        end = offset + length + 12
        if end > len(png):
            raise ValueError("PNG-Block überschreitet die Bildgröße.")
        chunk = png[offset:end]
        if zlib.crc32(chunk[4:-4]) != struct.unpack_from(">I", chunk, len(chunk) - 4)[0]:
            raise ValueError("PNG-Block hat eine ungültige Prüfsumme.")
        yield kind, chunk
        offset = end


def make_png_chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


@functools.lru_cache(maxsize=4)
def compress_png(png):
    chunks = list(png_chunks(png))
    image_blocks = [index for index, (kind, _) in enumerate(chunks) if kind == b"IDAT"]
    if not image_blocks or image_blocks[-1] - image_blocks[0] + 1 != len(image_blocks):
        raise ValueError("PNG hat keine zusammenhängenden Bilddaten.")
    start, stop = image_blocks[0], image_blocks[-1] + 1
    original = b"".join(chunk[8:-4] for _, chunk in chunks[start:stop])
    decoder = zlib.decompressobj()
    scanlines = decoder.decompress(original, max_length=MAX_SCANLINE_BYTES)
    if not decoder.eof or decoder.unused_data:
        raise ValueError("PNG-Bilddaten sind ungültig oder zu groß.")

    compressor = zlib.compressobj(level=9, strategy=zlib.Z_FILTERED)
    replacement = compressor.compress(scanlines) + compressor.flush()
    if len(replacement) + 12 >= len(original) + 12 * len(image_blocks):
        return png
    if zlib.decompress(replacement) != scanlines:
        raise ValueError("Neu komprimierte PNG-Bilddaten weichen vom Original ab.")

    # Die gefilterten Scan-Zeilen bleiben bytegleich. Alle anderen Blöcke,
    # insbesondere Farbprofil und Kanalbeschreibung, bleiben unverändert.
    return b"".join(
        [
            PNG_SIGNATURE,
            *(chunk for _, chunk in chunks[:start]),
            make_png_chunk(b"IDAT", replacement),
            *(chunk for _, chunk in chunks[stop:]),
        ]
    )


def compress_icns(data):
    if len(data) < 8 or struct.unpack_from(">4sI", data) != (b"icns", len(data)):
        raise ValueError("Ungültiger ICNS-Kopf.")
    result = []
    offset = 8
    while offset < len(data):
        if len(data) - offset < 8:
            raise ValueError("Unvollständiger ICNS-Eintrag.")
        kind, length = struct.unpack_from(">4sI", data, offset)
        end = offset + length
        if length < 8 or end > len(data):
            raise ValueError("Ungültige ICNS-Eintraglänge.")
        payload = data[offset + 8 : end]
        if payload.startswith(PNG_SIGNATURE):
            payload = compress_png(payload)
        result.append(struct.pack(">4sI", kind, len(payload) + 8) + payload)
        offset = end
    payloads = b"".join(result)
    return struct.pack(">4sI", b"icns", len(payloads) + 8) + payloads


def main():
    if len(sys.argv) != 3:
        print("Aufruf: compress_icon.py QUELLE.icns NEUES-ZIEL.icns", file=sys.stderr)
        return 64
    try:
        original = Path(sys.argv[1]).read_bytes()
        compressed = compress_icns(original)
        with Path(sys.argv[2]).open("xb") as output:
            output.write(compressed)
    except (OSError, ValueError, zlib.error) as error:
        print(f"ICNS-Kompression fehlgeschlagen: {error}", file=sys.stderr)
        return 65
    return 0


if __name__ == "__main__":
    sys.exit(main())
