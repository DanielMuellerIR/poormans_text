#!/usr/bin/env python3
"""Vergleicht echte Clientflächen, ohne Layoutfehler durch Streckung oder Verschieben zu verdecken."""

import argparse
import io
import json
from pathlib import Path
from PIL import Image, ImageChops, ImageCms, ImageStat


VIEWS = ("start", "options", "result", "documents", "failure", "profiles",
         "preview", "comparison", "selection", "receipt", "batch")
REFERENCE_NAMES = {f"{language}-{theme}-{view}" for language in ("de", "en")
                   for theme in ("light", "dark") for view in VIEWS}
SELECTION_NAMES = {f"{language}-{theme}-{view}" for language in ("de", "en")
                   for theme in ("light", "dark") for view in ("pages", "sheets", "slides", "notes", "book", "large")}
SETTINGS_NAMES = {f"{language}-{theme}-settings" for language in ("de", "en") for theme in ("light", "dark")}
DPI_STEPS = (96, 120, 144, 192)


def srgb(image):
    """Mac-Aufnahmen tragen das Bildschirmprofil, Windows liefert hier sRGB."""
    rgb = image.convert("RGB")
    profile = image.info.get("icc_profile")
    if not profile:
        return rgb
    source = ImageCms.ImageCmsProfile(io.BytesIO(profile))
    return ImageCms.profileToProfile(rgb, source, ImageCms.createProfile("sRGB"))


def check_controls(candidate, frame, names):
    width, height = frame["width"], frame["height"]
    left, top = frame["x"], frame["y"]
    fields = {node["id"]: node for node in frame["controls"] if node["id"]}
    with Image.open(candidate) as image:
        if min(left, top) < 0 or left + width > image.width or top + height > image.height:
            raise ValueError(f"Fensterinhalt außerhalb des Bildes in {candidate}")
        for name in names:
            field = fields.get(name)
            if not field or not field["focusable"]:
                raise ValueError(f"Fokusziel {name} fehlt in {candidate}")
            x, y = field["x"], field["y"]
            right, bottom = x + field["width"], y + field["height"]
            if not (0 <= x < right <= width and 0 <= y < bottom <= height):
                raise ValueError(f"Abgeschnittenes Feld {name} in {candidate}")
            # Ein leeres Feld kann bereits von UI Automation gemeldet werden.
            area = image.crop((left + x, top + y, left + right, top + bottom)).convert("L")
            low, high = area.getextrema()
            if high - low < 60:
                raise ValueError(f"Zu wenig Bildkontrast für {name} in {candidate}")


def check_settings(candidate):
    """Der Windows-Dialog hat keine SwiftUI-Vorlage. Sein Bild muss die fokussierbaren Felder zeigen."""
    frame = json.loads(candidate.with_suffix(".json").read_bytes())
    dpi = frame["dpi"]
    width, height = frame["width"], frame["height"]
    if (width, height) != (round(460 * dpi / 96), round(152 * dpi / 96)):
        raise ValueError(f"Unerwartete Größe der Einstellungen in {candidate}")
    check_controls(candidate, frame, ("appLanguage", "appAppearance", "applySettings"))
    return dict(view=candidate.stem, dpi=dpi, clientPixels=[width, height])


def compare(reference, candidate):
    frame = json.loads(candidate.with_suffix(".json").read_bytes())
    dpi = frame["dpi"]
    if dpi not in range(72, 769):
        raise ValueError(f"Unplausible DPI-Angabe in {candidate.name}")
    if candidate.stem in SELECTION_NAMES:
        names = ["selectionPositions", "selectionConvert", "selectionCancel", "selectionAll",
                 "selectionNone", "selectionReadAgain", "selectionComplete"]
        if candidate.stem.endswith("-sheets"):
            names.extend(["selectionVisibleSheets", "selectionCells"])
        if candidate.stem.endswith(("-slides", "-notes")):
            names.append("selectionNotes")
        check_controls(candidate, frame, names)
    # Mac-Referenzen werden in 2x aufgenommen. Nur die Referenz erhält den
    # Faktor der gemessenen DPI. Eine andere Fenstergröße bleibt ein Fehler.
    with Image.open(reference) as mac, Image.open(candidate) as windows:
        w, h = (round(value * dpi / 192) for value in mac.size)
        left, top = frame["x"], frame["y"]
        width, height = frame["width"], frame["height"]
        if min(left, top) < 0 or min(width, height) <= 0 or left + width > windows.width or top + height > windows.height:
            raise ValueError(f"Ungültige Clientfläche in {candidate.name}")
        target = srgb(windows).crop((left, top, left + width, top + height))
        expected = srgb(mac).resize((w, h), Image.Resampling.LANCZOS)
        area = (0, 0, min(w, width), min(h, height))
        diff = ImageChops.difference(expected.crop(area), target.crop(area))
        peak = ImageChops.lighter(ImageChops.lighter(diff.getchannel(0), diff.getchannel(1)), diff.getchannel(2))
        histogram = peak.histogram()
        pixels = area[2] * area[3]
        controls = [dict(id=node["id"], box=[round(node[key] * 96 / dpi, 2)
                    for key in ("x", "y", "width", "height")])
                    for node in frame["controls"] if node.get("id")]
        return dict(view=candidate.stem, dpi=dpi, referencePixels=[w, h], clientPixels=[width, height],
                    overlapPixels=pixels, changedPixels=pixels-histogram[0],
                    changedOver8=sum(histogram[9:]), maximumChannelDelta=peak.getextrema()[1],
                    meanRgbDelta=[round(value, 3) for value in ImageStat.Stat(diff).mean],
                    controls=controls, exact=histogram[0] == pixels and (w, h) == (width, height))


def statistics(rows):
    # Große und kleine Fenster tragen entsprechend ihrer Pixelfläche bei.
    pixels = sum(row["overlapPixels"] for row in rows)
    over = sum(row["changedOver8"] for row in rows)
    return dict(count=len(rows), overlapPixels=pixels,
                changedPixels=sum(row["changedPixels"] for row in rows),
                changedOver8=over, percentOver8=round(100 * over / pixels, 3) if pixels else None,
                sameSize=sum(row["clientPixels"] == row["referencePixels"] for row in rows),
                exact=sum(row["exact"] for row in rows))


def summarize(rows):
    by_dpi = {}
    by_view = {}
    for row in rows:
        by_dpi.setdefault(row["dpi"], []).append(row)
        by_view.setdefault(row["view"].rsplit("-", 1)[-1], []).append(row)
    return dict(all=statistics(rows),
                byDpi={dpi: statistics(group) for dpi, group in sorted(by_dpi.items())},
                byView={view: statistics(group) for view, group in sorted(by_view.items())})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("captures", type=Path, nargs="+")
    parser.add_argument("--require-exact", action="store_true")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--require-settings", action="store_true", help="Alle 16 Windows-Einstellungsfenster verlangen")
    group.add_argument("--selection-only", action="store_true", help="Die sechs Zustände der Inhaltsauswahl vergleichen")
    args = parser.parse_args()
    references = {frame.stem for frame in args.reference.glob("*.png")}
    if not references:
        raise SystemExit("Keine Referenzbilder")
    # Fehlt dasselbe Bild auf beiden Seiten, darf es nicht aus der Abnahme verschwinden.
    required = SELECTION_NAMES if args.selection_only else REFERENCE_NAMES
    if args.selection_only and references - required:
        parser.error("Eigener Referenzordner für die Inhaltsauswahl erforderlich")
    missing_references = sorted(required - references)
    expected = {(name, dpi) for name in references | required for dpi in DPI_STEPS}
    comparisons = []
    settings = []
    for folder in args.captures:
        for image in sorted(folder.glob("*.png")):
            reference = args.reference / image.name
            if image.stem in SETTINGS_NAMES and not args.selection_only:
                settings.append(check_settings(image))
            elif reference.is_file():
                comparisons.append(compare(reference, image))
    observed = set()
    for row in comparisons + settings:
        key = (row["view"], row["dpi"])
        if key in observed:
            parser.error(f"Doppelte Aufnahme für {key[0]} bei {key[1]} DPI. Architekturen getrennt vergleichen.")
        observed.add(key)
    missing = sorted(expected - observed)
    missing_settings = [] if args.selection_only else sorted(
        {(name, dpi) for name in SETTINGS_NAMES for dpi in DPI_STEPS} - observed)
    exact = bool(comparisons) and not missing_references and not missing and all(row["exact"] for row in comparisons)
    print(json.dumps(dict(comparisons=comparisons, summary=summarize(comparisons), missingReferences=missing_references,
                          missing=missing, exact=exact, settings=settings, missingSettings=missing_settings),
                     ensure_ascii=False))
    if not comparisons or (args.require_exact and not exact) or (args.require_settings and missing_settings):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
