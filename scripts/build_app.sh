#!/usr/bin/env bash

set -euo pipefail

script_directory="$(cd "$(dirname "$0")" && pwd)"
project_root="$(cd "$script_directory/.." && pwd)"
build_configuration="${1:-${CONFIGURATION:-release}}"

case "$build_configuration" in
    debug|release) ;;
    *)
        echo "Aufruf: ./build.sh [debug|release]" >&2
        exit 64
        ;;
esac

bundle_root="$project_root/.build/app"
bundle_path="$bundle_root/Poor Man's Text.app"
contents_path="$bundle_path/Contents"
bundled_cli="$contents_path/Resources/poormans-text"
bundled_license="$contents_path/Resources/LICENSE.txt"
bundled_sparkle_license="$contents_path/Resources/Sparkle-LICENSE.txt"
bundled_icon="$contents_path/Resources/AppIcon.icns"
sparkle_framework="$contents_path/Frameworks/Sparkle.framework"
root_app="$project_root/Poor Man's Text.app"
root_cli="$project_root/poormans-text"

cd "$project_root"
build_arguments=(--build-system swiftbuild --configuration "$build_configuration")
if [ "$build_configuration" = "release" ]; then
    # App und einzeln kopierbare CLI enthalten je einen eigenen Kern.
    # Bei der Universal-Ausgabe fällt der Größenunterschied vierfach an.
    build_arguments+=(--arch arm64 --arch x86_64 -Xswiftc -Osize)
fi

swift build "${build_arguments[@]}" --product PoorMansTextApp
swift build "${build_arguments[@]}" --product poormans-text
binary_directory="$(swift build "${build_arguments[@]}" --show-bin-path)"
"$script_directory/build_icon.sh"

if [ "$build_configuration" = "release" ]; then
    lipo "$binary_directory/PoorMansTextApp" -verify_arch arm64
    lipo "$binary_directory/PoorMansTextApp" -verify_arch x86_64
    lipo "$binary_directory/poormans-text" -verify_arch arm64
    lipo "$binary_directory/poormans-text" -verify_arch x86_64
fi

# Das Bundle ist ein vollständig generiertes Artefakt unter .build. Ein alter
# lokaler Test-Build wird nur innerhalb dieses eindeutig begrenzten Pfads ersetzt.
/bin/rm -rf -- "$bundle_path"

mkdir -p "$contents_path/MacOS" "$contents_path/Resources" "$contents_path/Frameworks"
cp "$binary_directory/PoorMansTextApp" "$contents_path/MacOS/PoorMansTextApp"
cp "$binary_directory/poormans-text" "$bundled_cli"
cp "$project_root/LICENSE" "$bundled_license"
cp "$project_root/App/Markdown-LICENSES.txt" "$contents_path/Resources/Markdown-LICENSES.txt"
cp -R "$project_root/App/en.lproj" "$project_root/App/de.lproj" "$contents_path/Resources/"
cp "$project_root/.build/icon/AppIcon.icns" "$bundled_icon"
cp "$project_root/App/Info.plist" "$contents_path/Info.plist"
chmod 755 "$contents_path/MacOS/PoorMansTextApp" "$bundled_cli"

# Kurzbefehle liest nur die Metadaten im ausgelieferten Bundle. SwiftBuild
# erzeugt die Konstanten; Apples Prozessor prüft beide Architekturen.
python3 "$script_directory/build_app_intents.py" \
    "$binary_directory" "$bundle_path" "$build_configuration"

# SwiftPM linkt Sparkle, kopiert das dynamische Framework aber nicht in ein
# selbst gebautes App-Bundle. `ditto` erhält die für Frameworks nötigen
# Symlinks und Rechte. Ohne diesen Schritt startet die App gar nicht: dyld
# findet Sparkle zur Laufzeit nur unter Contents/Frameworks.
sparkle_source="$(find "$project_root/.build/artifacts/sparkle" \
    -type d -name Sparkle.framework -print -quit 2>/dev/null || true)"
if [ -z "$sparkle_source" ]; then
    echo "Sparkle.framework fehlt nach dem SwiftPM-Build." >&2
    exit 70
fi
ditto "$sparkle_source" "$sparkle_framework"
# Die App ist nicht sandboxed. Sparkles XPC-Dienste sind damit weder aktiviert
# noch nötig und werden bewusst nicht ausgeliefert.
/bin/rm -rf -- "$sparkle_framework/Versions/B/XPCServices" "$sparkle_framework/XPCServices"

# Die Lizenz der Fremdkomponente gehört in die verteilte App, nicht nur ins
# Quellverzeichnis.
sparkle_license="$(find "$project_root/.build/artifacts/sparkle" \
    -type f -name LICENSE -print -quit 2>/dev/null || true)"
if [ -z "$sparkle_license" ]; then
    echo "Sparkles Lizenzdatei fehlt nach dem SwiftPM-Build." >&2
    exit 70
fi
cp "$sparkle_license" "$bundled_sparkle_license"

symbol_uuids() {
    xcrun dwarfdump --uuid "$1" | awk '/^UUID: / { print $2, $3 }' | LC_ALL=C sort
}

# Strip verändert nur die App-Kopie, nachdem das dSYM gesichert wurde.
prepare_release_binary() {
    local binary="$1" source="$2" before after
    "$script_directory/archive-dsym.sh" "$source" "$symbols_root"
    before="$(symbol_uuids "$source")"
    strip -S -x "$binary"
    after="$(symbol_uuids "$binary")"
    if [ "$before" != "$after" ]; then
        echo "Mach-O-UUID stimmt nicht mit dem Swift-Build überein: $binary" >&2
        exit 70
    fi
}

# Nur Release-Kopien verkleinern. Debug-Builds und SwiftPM-Ausgaben behalten
# ihre Symbole für Quellzeilen im Debugger.
if [ "$build_configuration" = "release" ]; then
    symbols_root="$project_root/release-symbols/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$contents_path/Info.plist")"
    prepare_release_binary "$contents_path/MacOS/PoorMansTextApp" "$binary_directory/PoorMansTextApp"
    prepare_release_binary "$bundled_cli" "$binary_directory/poormans-text"
fi

"$script_directory/sign_bundle.sh" "$bundle_path" -

# Sichtbare, gitignorierte Artefakte im Repo-Root erleichtern lokale Prüfungen.
/bin/rm -rf -- "$root_app" "$root_cli"
ditto "$bundle_path" "$root_app"
ditto "$bundled_cli" "$root_cli"
chmod 755 "$root_cli"

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$root_app/Contents/Info.plist")"
expected_version="Poor Man's Text $version"
actual_version="$("$root_cli" --version)"
if [ "$actual_version" != "$expected_version" ]; then
    echo "CLI-Version stimmt nicht mit dem App-Bundle überein." >&2
    exit 70
fi

echo "BUILD OK: $root_app ($version, $build_configuration); CLI: $root_cli"
