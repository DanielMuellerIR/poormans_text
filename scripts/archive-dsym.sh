#!/usr/bin/env bash
# Private Symbolarchive werden vollständig geprüft und ohne Überschreiben abgelegt.
set -euo pipefail
umask 077

binary="$1"
symbols_root="$2"
legacy_dsym="${3:-}"
name="${binary##*/}"
bundle="$name.dSYM"

symbol_uuids() {
    xcrun dwarfdump --uuid "$1" | awk '/^UUID: / { print $2, $3 }' | LC_ALL=C sort
}

manifest() (
    cd "$1"
    if [ ! -f "$bundle/Contents/Resources/DWARF/$name" ] ||
       [ -n "$(find "$bundle" ! -type d ! -type f -print -quit)" ]; then
        echo "Ungültiger dSYM-Inhalt: $1/$bundle" >&2
        exit 70
    fi
    find "$bundle" -type f -print0 | xargs -0 /usr/bin/shasum -a 256 | LC_ALL=C sort
)

verify_archive() (
    local input="$1" unpacked
    if [ ! -f "$input" ] || [ -L "$input" ]; then
        echo "Ungültiges dSYM-Archiv: $input" >&2
        exit 70
    fi
    unpacked="$(mktemp -d "$stage/verify.XXXXXXXX")"
    /usr/bin/tar -xJf "$input" -C "$unpacked"
    if [ ! -f "$unpacked/SHA256SUMS" ] || [ -L "$unpacked/SHA256SUMS" ] ||
       [ -n "$(find "$unpacked" -mindepth 1 -maxdepth 1 ! -name "$bundle" ! -name SHA256SUMS -print -quit)" ]; then
        echo "Unerwarteter Archivinhalt: $input" >&2
        exit 70
    fi
    manifest "$unpacked" > "$unpacked/actual.sha256"
    if ! cmp -s "$unpacked/SHA256SUMS" "$unpacked/actual.sha256" ||
       [ "$(symbol_uuids "$unpacked/$bundle")" != "$uuids" ] ||
       { [ -n "$expected_manifest" ] && ! cmp -s "$expected_manifest" "$unpacked/actual.sha256"; }; then
        echo "SHA-256 oder Mach-O-UUID stimmt nicht: $input" >&2
        exit 70
    fi
)

uuids="$(symbol_uuids "$binary")"
uuid_key="$(awk '{ printf "%s%s", (NR == 1 ? "" : "+"), $1 }' <<< "$uuids")"
if [[ ! "$uuid_key" =~ ^[0-9A-Fa-f-]{36}(\+[0-9A-Fa-f-]{36})*$ ]]; then
    echo "Keine Mach-O-UUID gefunden: $binary" >&2
    exit 70
fi
archive_dir="$symbols_root/$uuid_key"
mkdir -p "$archive_dir"
archive_dir="$(cd "$archive_dir" && pwd)"
destination="$archive_dir/$bundle.tar.xz"
stage="$(mktemp -d "$archive_dir/.symbols.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT

expected_manifest=""
if [ -n "$legacy_dsym" ]; then
    if [ "${legacy_dsym##*/}" != "$bundle" ] || [ "$(symbol_uuids "$legacy_dsym")" != "$uuids" ]; then
        echo "Unerwartetes altes dSYM: $legacy_dsym" >&2
        exit 70
    fi
    expected_manifest="$stage/legacy.sha256"
    manifest "$(dirname "$legacy_dsym")" > "$expected_manifest"
fi
if [ -e "$destination" ] || [ -L "$destination" ]; then
    verify_archive "$destination"
else
    if [ -n "$legacy_dsym" ]; then
        source_directory="$(dirname "$legacy_dsym")"
    elif [ -d "$binary.dSYM" ] && [ ! -L "$binary.dSYM" ] &&
         [ "$(symbol_uuids "$binary.dSYM")" = "$uuids" ]; then
        source_directory="$(dirname "$binary")"
    else
        source_directory="$stage"
        xcrun dsymutil "$binary" -o "$stage/$bundle"
    fi
    manifest "$source_directory" > "$stage/SHA256SUMS"
    candidate="$stage/$bundle.tar.xz"
    COPYFILE_DISABLE=1 /usr/bin/tar --options xz:compression-level=3 -cJf "$candidate" \
        -C "$source_directory" "$bundle" -C "$stage" SHA256SUMS
    verify_archive "$candidate"
    # Zwei Builds derselben UUID dürfen einander kein früheres Archiv ersetzen.
    if ! ln -h "$candidate" "$destination" 2>/dev/null; then
        verify_archive "$destination"
    fi
fi
echo "dSYM: $destination"
