#!/usr/bin/env bash
# Prüft Format und SHA-256-Hash einer Release-Prüfsummendatei direkt im Artefaktordner.
verify_dmg_checksum() {
    local dmg="$1" checksum="$2"
    local checksum_lines checksum_line expected_name
    checksum_lines="$(awk 'END { print NR }' "$checksum")"
    checksum_line="$(head -n 1 "$checksum")"
    expected_name="$(basename "$dmg")"
    if [ "$checksum_lines" != "1" ] \
       || [[ ! "$checksum_line" =~ ^([[:xdigit:]]{64})[[:space:]][[:space:]\*](.+)$ ]] \
       || [ "${BASH_REMATCH[2]}" != "$expected_name" ]; then
        echo "Die SHA-256-Datei benennt nicht exakt das erwartete DMG." >&2
        return 65
    fi
    (
        cd "$(dirname "$checksum")"
        shasum -a 256 -c "$(basename "$checksum")"
    )
}
