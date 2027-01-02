#!/bin/bash
# Erstellt eine isolierte App für den Bildschirmvergleich. Kein Fokuswechsel.
set -euo pipefail
: "${AGENT_WORK:?Use a temporary build directory}"
[[ $# = 1 || $# = 2 ]] || { echo "usage: $0 OUTPUT_DIRECTORY [SELECTION_FIXTURES]" >&2; exit 64; }
unset PMT_SELECTION_INPUTS
if [[ $# = 2 ]]; then
    inputs="$(cd "$2" && pwd)"
    for file in pages.pdf sheets.xlsx slides.pptx book.epub large.epub; do test -f "$inputs/$file"; done
    export PMT_SELECTION_INPUTS="$inputs"
fi
dest="$1"
mkdir "$dest"
dest="$(cd "$dest" && pwd)"
scripts="$(cd "$(dirname "$0")" && pwd)"
root="$(git rev-parse --show-toplevel)"
work="$AGENT_WORK/mac-reference"
mkdir -p "$work/project" "$work/data"
# Die historische Vergleichsmatrix bleibt reproduzierbar. Beim Prüfen des
# aktuellen Fensters auch noch nicht eingecheckte Swift-Dateien aufnehmen.
if [[ "${PMT_CAPTURE_CURRENT:-0}" == 1 ]]; then
    (cd "$root" && tar -cf - Package.swift Package.resolved Sources Tests App) | tar -xf - -C "$work/project"
else
    git -C "$root" archive a5ec5d1 Package.swift Package.resolved Sources Tests App | tar -xf - -C "$work/project"
fi
cd "$work/project"
app=Sources/PoorMansTextApp
# Die private Vorschau wird mit dem Originalcode innerhalb derselben Datei aufgerufen.
python3 - "$app/ContentView.swift" "$app/ConversionOptionsView.swift" "$app/ContentSelectionView.swift" <<'PYTHON'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
s = p.read_text()
s = s.replace("    var body: some View {", """    var referenceComparison: Bool? = nil
    var referenceExpanded = false
    @ViewBuilder var body: some View {
        if let referenceComparison {
            previewSheet(referenceComparison ? .comparison : .preview, id: UUID())
        } else { applicationBody }
    }
    private var applicationBody: some View {""", 1)
if "@State var showsOptions" in s:
    s = s.replace("} else { applicationBody }", "} else { applicationBody.onAppear { showsOptions = referenceExpanded } }")
else:
    s = s.replace("ConversionOptionsView(", "ConversionOptionsView(referenceExpanded: referenceExpanded,", 1)
p.write_text(s)
# Im Referenzprogramm denselben DisclosureGroup-Inhalt mit definiertem
# Anfangszustand aufnehmen. Kein Fokuswechsel oder globaler Tastendruck.
p = pathlib.Path(sys.argv[2])
s = p.read_text().replace("    @ObservedObject var settings:", "    var referenceExpanded = false\n    @ObservedObject var settings:", 1)
p.write_text(s.replace('DisclosureGroup("Conversion Options")', 'DisclosureGroup("Conversion Options", isExpanded: .constant(referenceExpanded))', 1))
# Nach Laden der echten Übersicht nur die Eingabewerte des Testfalls setzen.
# Das Layout, die lesbaren Positionen und die Validierung kommen aus der App.
p = pathlib.Path(sys.argv[3])
s = p.read_text()
marker = "            includeNotes = app.settings.values.presentationIncludeNotes"
if s.count(marker) != 1:
    raise SystemExit("Referenzzustand der Inhaltsauswahl fehlt")
s = s.replace("struct ContentSelectionView: View {", "struct ContentSelectionView: View {\n    var referenceCase: String?", 1)
p.write_text(s.replace(marker, marker + """
            switch referenceCase {
            case "pages": positions = "1,3"
            case "sheets": positions = "1"; cells = "A1:B2"
            case "notes", "slides": positions = "2"; includeNotes = referenceCase == "notes"
            case "book": positions = "2"
            case "large": positions = "1000,799,801,1-2,799"
            default: break
            }""" + ("""
            updatePositions(positions, choices: current.choices)""" if "func updatePositions(" in s else "")))
PYTHON
# Der Profilmanager ist in der App nur über das zugehörige Sheet erreichbar.
sed -i '' 's/private var manager: some View/var manager: some View/' "$app/ProfileControls.swift"
sed -n '/^@MainActor$/,$p' "$app/PoorMansTextApp.swift" > "$work/chooser"
cp "$scripts/MacReference.swift" "$app/PoorMansTextApp.swift"
cat "$work/chooser" >> "$app/PoorMansTextApp.swift"
extra=()
if [[ "${PMT_CAPTURE_CURRENT:-0}" == 1 ]]; then extra=(-Xswiftc -DPMT_CURRENT_CAPTURE); fi
swift build --disable-automatic-resolution --product PoorMansTextApp ${extra[@]+"${extra[@]}"} > "$work/build.log" 2>&1 || {
    grep -F 'error:' "$work/build.log" | head -12
    exit 1
}
bundle="$work/PMTReference.app/Contents"
mkdir -p "$bundle"/{MacOS,Resources,Frameworks}
cp .build/debug/PoorMansTextApp "$bundle/MacOS/PMTReference"
cp -R App/{en,de}.lproj "$bundle/Resources/"
ditto "$(find .build/artifacts -type d -name Sparkle.framework -print -quit)" "$bundle/Frameworks/Sparkle.framework"
cat > "$bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>PMTReference</string>
<key>CFBundleIdentifier</key><string>org.poormanstext.ui-reference</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
if [[ "${PMT_CAPTURE_CURRENT:-0}" == 1 ]]; then
    swiftc "$scripts/MacAccessibility.swift" -o "$work/check-ax"
fi
export PMT_CAPTURE="$work/data"
for language in de en; do
    for theme in light dark; do
        if [[ -n "${PMT_ONLY_VARIANT:-}" && "$language-$theme" != "$PMT_ONLY_VARIANT" ]]; then continue; fi
        export PMT_VARIANT="$language-$theme"
        "$bundle/MacOS/PMTReference" -AppleLanguages "($language)" -CLIInstallDeclined YES -PandocInstallDeclined YES > "$work/app.log" 2>&1 &
        pid=$!
        trap 'kill "$pid" 2>/dev/null || true' EXIT
        while kill -0 "$pid" 2>/dev/null; do
            if [[ -f "$PMT_CAPTURE/capture" ]]; then
                read -r window name < "$PMT_CAPTURE/capture"
                [[ "$window" =~ ^[0-9]+$ && "$name" =~ ^[a-z-]+$ ]]
                screencapture -o -x -l"$window" "$dest/$name.png"
                if [[ -x "$work/check-ax" ]]; then
                    "$work/check-ax" "$pid" "$name"
                fi
                rm "$PMT_CAPTURE/capture"
            fi
            sleep 0.1
        done
        wait "$pid" || { tail -12 "$work/app.log"; exit 1; }
        trap - EXIT
    done
done
if [[ -z "${PMT_SELECTION_INPUTS:-}" ]]; then
    cp "$PMT_CAPTURE/receipt.pdf" "$dest/receipt.pdf"
fi
