#!/usr/bin/env bash
# Baut, signiert, notarisiert und installiert App sowie CLI.
set -euo pipefail

script_directory="$(cd "$(dirname "$0")" && pwd)"
project_root="$(cd "$script_directory/.." && pwd)"
# shellcheck source=install_transaction.sh
source "$script_directory/install_transaction.sh"
# shellcheck source=cli_target.sh
source "$script_directory/cli_target.sh"
# shellcheck source=install_modes.sh
source "$script_directory/install_modes.sh"
cd "$project_root"

# Dieses Skript trägt beide notarisierten Wege, weil sie sich Build, Signatur,
# App-Notarisierung und Zielprüfung vollständig teilen. Die Root-Wrapper wählen
# den Ausschnitt: install.sh installiert ohne DMG, release.sh baut das DMG und
# installiert nicht. `./install.sh --with-dmg` schaltet beides in einem Lauf ein;
# das ist der Weg zu einem vollständigen, mit verify_release.sh prüfbaren Release.
# Die Auswertung selbst steht in install_modes.sh, damit sie testbar bleibt.
poormans_text_parse_install_modes "$@" || exit $?
# --no-notarize ist dominant: der Lauf endet dann direkt nach Build und Signatur,
# ohne DMG und ohne /Applications — beides wäre ohne Ticket ohnehin unzulässig.
# Die Wrapper reichen ihre Modus-Flags trotzdem durch; sie laufen hier ins Leere.

if [ "$notarize" -eq 1 ]; then
    # shellcheck source=notary_profile.sh
    source "$script_directory/notary_profile.sh"
    poormans_text_require_notary_profile
fi

sign_identity="${POORMANS_TEXT_SIGN_IDENTITY:-}"
if [ -z "$sign_identity" ]; then
    sign_identity="$(security find-identity -v -p codesigning \
        | awk -F'"' '/Developer ID Application/{print $2; exit}')"
fi
if [ -z "$sign_identity" ]; then
    echo "Kein Developer-ID-Application-Zertifikat im Schlüsselbund gefunden." >&2
    exit 69
fi
echo "Developer-ID-Signatur verfügbar"

"$script_directory/build_app.sh" release
app="$project_root/.build/app/Poor Man's Text.app"
root_app="$project_root/Poor Man's Text.app"
root_cli="$project_root/poormans-text"
[ -d "$app" ] || { echo "Build-Ergebnis fehlt: $app" >&2; exit 70; }

echo "Signiere App und CLI mit Developer ID und Hardened Runtime …"
"$script_directory/sign_bundle.sh" "$app" "$sign_identity"

remove_exact_path() {
    /bin/rm -rf -- "$1"
}

refresh_root_artifacts() {
    remove_exact_path "$root_app"
    remove_exact_path "$root_cli"
    ditto "$app" "$root_app"
    ditto "$app/Contents/Resources/poormans-text" "$root_cli"
    chmod 755 "$root_cli"
}

if [ "$notarize" -eq 0 ]; then
    "$script_directory/verify_bundle.sh" "$app" --signed
    refresh_root_artifacts
    version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
    echo "BUILD OK: $root_app ($version, Developer ID, nicht notarisiert)"
    exit 0
fi

temporary_directory="$(mktemp -d "$project_root/.build/poormans-notary.XXXXXX")"
rename_directory=""
privileged_rename_directory=""
published_checksum=0
published_dmg=0
cleanup() {
    local original_status=$?
    local installation_cleanup_status=0
    local artifact_cleanup_status=0
    local helper_cleanup_status=0
    if declare -F cleanup_installation >/dev/null; then
        cleanup_installation || installation_cleanup_status=$?
    fi
    if [ "${published_dmg:-0}" -eq 1 ] || [ "${published_checksum:-0}" -eq 1 ]; then
        if poormans_text_release_artifacts_are_published; then
            # Gilt auch für den reinen Release-Weg: Ein Signal direkt nach dem
            # finalen Move darf ein vollständig identisches Paar nicht halb
            # entfernen.
            published_dmg=0
            published_checksum=0
        else
            poormans_text_discard_tracked_release_artifacts || artifact_cleanup_status=$?
        fi
    fi
    if [ -n "$privileged_rename_directory" ]; then
        if ! /usr/bin/sudo /bin/rm -rf -- "$privileged_rename_directory"; then
            echo "Der geschützte Installationshelfer konnte nicht entfernt werden: $privileged_rename_directory" >&2
            helper_cleanup_status=74
        fi
    fi
    if [ -n "$rename_directory" ]; then
        /bin/rm -rf -- "$rename_directory"
    fi
    /bin/rm -rf -- "$temporary_directory"
    if [ "$installation_cleanup_status" -ne 0 ] || [ "$artifact_cleanup_status" -ne 0 ] \
       || [ "$helper_cleanup_status" -ne 0 ]; then
        trap - EXIT
        if [ "$installation_cleanup_status" -ne 0 ]; then
            exit "$installation_cleanup_status"
        fi
        if [ "$artifact_cleanup_status" -ne 0 ]; then
            exit "$artifact_cleanup_status"
        fi
        exit "$helper_cleanup_status"
    fi
    return "$original_status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

rename_directory="$(/usr/bin/mktemp -d /private/var/tmp/poormans-rename.XXXXXX)"
rename_path="$rename_directory/rename-path"
/usr/bin/cc -std=c11 -Wall -Wextra -o "$rename_path" "$script_directory/rename_path.c"
rename_digest="$(/usr/bin/shasum -a 256 < "$rename_path")"

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
dist_directory="$project_root/dist"
dmg="$dist_directory/Poor-Mans-Text-$version.dmg"
checksum="$dmg.sha256"
# Nur der Release-Weg legt diese Artefakte an. Ein reiner Installationslauf darf
# nicht daran scheitern, dass das DMG dieser Version schon veröffentlicht ist.
if [ "$make_dmg" -eq 1 ]; then
    for final_artifact in "$dmg" "$checksum"; do
        if [ -e "$final_artifact" ] || [ -L "$final_artifact" ]; then
            echo "Das Release-Artefakt existiert bereits und wird nicht überschrieben: $final_artifact" >&2
            exit 73
        fi
    done
fi
staged_dmg="$temporary_directory/$(basename "$dmg")"
staged_checksum="$temporary_directory/$(basename "$checksum")"

notarize_and_check_log() {
    local artifact="$1"
    local label="$2"
    local response="$temporary_directory/$label-response.json"
    local log="$temporary_directory/$label-log.json"

    xcrun notarytool submit "$artifact" \
        --keychain-profile "$NOTARY_PROFILE" \
        --wait \
        --output-format json > "$response"

    local status submission_id
    status="$(plutil -extract status raw -o - "$response")"
    submission_id="$(plutil -extract id raw -o - "$response")"
    if [ "$status" != "Accepted" ]; then
        echo "Notarisierung für $label nicht akzeptiert: $status" >&2
        exit 65
    fi

    xcrun notarytool log "$submission_id" \
        --keychain-profile "$NOTARY_PROFILE" "$log" >/dev/null
    if plutil -extract issues xml1 -o - "$log" 2>/dev/null | grep -q '<dict>'; then
        echo "Das akzeptierte Notary-Log für $label enthält Hinweise oder Warnungen." >&2
        exit 65
    fi
    echo "NOTARY OK: $label"
}

archive="$temporary_directory/Poor-Mans-Text.zip"
echo "Reiche App zur Notarisierung ein und warte auf Apple …"
ditto -c -k --keepParent "$app" "$archive"
notarize_and_check_log "$archive" "app"

echo "Hefte das Notarisierungs-Ticket an …"
xcrun stapler staple "$app"
"$script_directory/verify_bundle.sh" "$app" --notarized
refresh_root_artifacts

# Veröffentlicht das fertige Paar aus DMG und Prüfsumme in dist/.
#
# Die finale DMG-Datei erscheint zuletzt und kennzeichnet ein vollständiges Paar.
# Nach einem Signal zählt die sichtbare Identität, weil der atomare Move bereits
# vollzogen sein kann, obwohl der Prozess einen Fehlerstatus zurückliefert.
publish_release_artifacts() {
    /bin/mkdir -p -- "$dist_directory"
    checksum_identity="$(/usr/bin/stat -f '%d:%i' "$staged_checksum")"
    dmg_identity="$(/usr/bin/stat -f '%d:%i' "$staged_dmg")"
    published_checksum=1
    "$rename_path" move "$staged_checksum" "$checksum" || true
    if ! poormans_text_path_matches_identity "$checksum" "$checksum_identity"; then
        local checksum_cleanup_status=0
        poormans_text_discard_published_checksum || checksum_cleanup_status=$?
        echo "Die Prüfsumme konnte nicht veröffentlicht werden." >&2
        if [ "$checksum_cleanup_status" -ne 0 ]; then
            return "$checksum_cleanup_status"
        fi
        return 74
    fi
    published_dmg=1
    "$rename_path" move "$staged_dmg" "$dmg" || true
    local verification_status=0
    poormans_text_verify_or_discard_release_artifacts || verification_status=$?
    if [ "$verification_status" -ne 0 ]; then
        echo "Das veröffentlichte DMG-/Prüfsummenpaar hat die Identitätsprüfung nicht bestanden." >&2
        return "$verification_status"
    fi
    if [ "${do_install:-0}" -eq 1 ]; then
        installation_state="published"
        created_cli=0
    fi
}

if [ "$make_dmg" -eq 1 ]; then
    echo "Erzeuge und signiere das Distributions-DMG …"
    "$script_directory/create_dmg.sh" "$app" "$staged_dmg"
    codesign --force --sign "$sign_identity" --timestamp "$staged_dmg"
    "$script_directory/verify_dmg.sh" "$staged_dmg" --signed

    echo "Reiche das DMG zur Notarisierung ein und warte auf Apple …"
    notarize_and_check_log "$staged_dmg" "dmg"
    xcrun stapler staple "$staged_dmg"
    "$script_directory/verify_dmg.sh" "$staged_dmg" --notarized
    (
        cd "$temporary_directory"
        shasum -a 256 "$(basename "$staged_dmg")" > "$(basename "$staged_checksum")"
    )
fi

if [ "$do_install" -eq 0 ]; then
    # Reiner Release-Lauf: Es folgt keine Installation mehr, die noch scheitern
    # könnte, also wird jetzt veröffentlicht.
    publish_release_artifacts || exit $?
    echo "RELEASE OK: $dmg ($version)"
    exit 0
fi
# Im kombinierten Lauf bleiben DMG und Prüfsumme bis nach der bestandenen
# Installationsprüfung im temporären Bereich. Sonst hinterließe jeder spätere
# Fehler ein vollständig aussehendes Release-Paar, an dessen Existenzprüfung der
# nächste Lauf scheitert.

destination_app="/Applications/Poor Man's Text.app"

cli_directory="${CLI_INSTALL_DIR:-$(poormans_text_default_cli_directory)}"
case "$cli_directory" in
    /*) ;;
    *) echo "CLI_INSTALL_DIR muss ein absoluter Pfad sein." >&2; exit 64 ;;
esac
cli_directory="$(poormans_text_normalize_path "$cli_directory")"
destination_cli="$cli_directory/poormans-text"
installed_cli="$destination_app/Contents/Resources/poormans-text"

expected_requirement="$(codesign -d -r- "$app" 2>&1 | sed -n 's/^designated => //p')"
[ -n "$expected_requirement" ] || { echo "Designated Requirement der neuen App fehlt." >&2; exit 65; }

app_matches_release_identity() {
    local candidate="$1"
    [ -d "$candidate" ] && [ ! -L "$candidate" ] || return 1
    codesign --verify --deep --strict "$candidate" >/dev/null 2>&1 || return 1
    local candidate_requirement
    candidate_requirement="$(codesign -d -r- "$candidate" 2>&1 | sed -n 's/^designated => //p')"
    [ "$candidate_requirement" = "$expected_requirement" ]
}

validate_existing_app() {
    local candidate="$1"
    if ! app_matches_release_identity "$candidate"; then
        echo "Das vorhandene App-Ziel hat nicht die erwartete Developer-ID-Signatur: $candidate" >&2
        return 1
    fi
    if ! xcrun stapler validate "$candidate" >/dev/null 2>&1; then
        echo "Das vorhandene App-Ziel hat kein gültiges Notarisierungs-Ticket: $candidate" >&2
        return 1
    fi
}

if [ -e "$destination_app" ] || [ -L "$destination_app" ]; then
    validate_existing_app "$destination_app" || exit 73
fi

if [ -L "$destination_cli" ]; then
    existing_link="$(readlink "$destination_cli")"
    if [ "$existing_link" != "$installed_cli" ]; then
        echo "Das vorhandene CLI-Symbolic-Link zeigt auf ein fremdes Ziel: $destination_cli" >&2
        exit 73
    fi
elif [ -e "$destination_cli" ]; then
    echo "Eine vorhandene reguläre CLI-Datei wird nicht automatisch ersetzt: $destination_cli" >&2
    exit 73
fi

current_command="$(command -v poormans-text 2>/dev/null || true)"
if [ -n "$current_command" ] \
   && [ "$(poormans_text_normalize_path "$current_command")" != "$destination_cli" ]; then
    echo "Ein anderes poormans-text liegt früher im PATH: $current_command" >&2
    echo "CLI_INSTALL_DIR passend wählen oder das alte Ziel zuerst bewusst entfernen." >&2
    exit 73
fi

if ! poormans_text_path_contains_directory "$cli_directory"; then
    echo "CLI_INSTALL_DIR liegt nicht im aktuellen PATH: $cli_directory" >&2
    exit 64
fi

needs_admin=0
if [ ! -w /Applications ] || { [ -d "$cli_directory" ] && [ ! -w "$cli_directory" ]; }; then
    needs_admin=1
fi
if [ ! -d "$cli_directory" ] && [ ! -w "$(dirname "$cli_directory")" ]; then
    needs_admin=1
fi
install_rename_path="$rename_path"
if [ "$needs_admin" -eq 1 ]; then
    if /usr/bin/sudo -n /usr/bin/true 2>/dev/null; then
        : # Ein vorhandener sudo-Zeitstempel erlaubt auch einen headless Lauf.
    elif [ ! -t 0 ]; then
        echo "Installation benötigt Administratorrechte und muss in einem Terminal laufen." >&2
        exit 77
    else
        /usr/bin/sudo -v
    fi
    # Nur die geprüfte Kopie im privaten Root-Verzeichnis wird mit sudo ausgeführt.
    privileged_rename_directory="$(/usr/bin/sudo /usr/bin/mktemp -d /private/var/tmp/poormans-root-rename.XXXXXX)"
    install_rename_path="$privileged_rename_directory/rename-path"
    /usr/bin/sudo /usr/bin/tee "$install_rename_path" < "$rename_path" >/dev/null
    privileged_rename_digest="$(/usr/bin/sudo /usr/bin/shasum -a 256 "$install_rename_path")"
    if [ "${rename_digest%% *}" != "${privileged_rename_digest%% *}" ]; then
        echo "Der Installationshelfer hat die Integritätsprüfung nicht bestanden." >&2
        exit 65
    fi
    /usr/bin/sudo /bin/chmod 700 "$install_rename_path"
fi

if pgrep -x PoorMansTextApp >/dev/null 2>&1; then
    echo "Beende die laufende App vor der Installation …"
    pkill -x PoorMansTextApp || true
    sleep 1
fi

install_token="$(uuidgen | tr '[:upper:]' '[:lower:]')"
staged_app="/Applications/.PoorMansText-install-$install_token.app"
staged_cli="$cli_directory/.poormans-text-install-$install_token"
installation_state="preparing"
had_existing_app=0
created_cli=0
new_app_identity=""
old_app_identity=""
new_cli_identity=""
cli_state="untouched"

move_install_path() {
    run_install_command "$install_rename_path" move "$1" "$2"
}

swap_install_paths() {
    run_install_command "$install_rename_path" swap "$1" "$2"
}

remove_install_path() {
    run_install_command /bin/rm -rf -- "$1"
}

run_install_command() {
    if [ "$needs_admin" -eq 1 ]; then
        /usr/bin/sudo "$@"
    else
        "$@"
    fi
}

cleanup_installation() {
    poormans_text_cleanup_installation
}

rollback_app_installation() {
    cleanup_installation
}

if [ ! -d "$cli_directory" ]; then
    if [ "$needs_admin" -eq 1 ]; then
        sudo mkdir -p "$cli_directory"
    else
        mkdir -p "$cli_directory"
    fi
fi

if ! run_install_command /usr/bin/ditto "$app" "$staged_app"; then
    remove_install_path "$staged_app" || true
    echo "Die neue App konnte nicht in /Applications gestagt werden." >&2
    exit 74
fi
new_app_identity="$(poormans_text_path_identity "$staged_app")"
if [ -z "$new_app_identity" ]; then
    echo "Die Identität der gestagten App konnte nicht bestimmt werden." >&2
    exit 74
fi
installation_state="staged"
if ! "$script_directory/verify_bundle.sh" "$staged_app" --notarized; then
    echo "Die gestagte App hat die Distributionsprüfung nicht bestanden." >&2
    exit 65
fi

if [ -e "$destination_app" ] || [ -L "$destination_app" ]; then
    validate_existing_app "$destination_app" || exit 73
    old_app_identity="$(poormans_text_path_identity "$destination_app")"
    if [ -z "$old_app_identity" ]; then
        echo "Die Identität der vorhandenen App konnte nicht bestimmt werden." >&2
        exit 74
    fi
    had_existing_app=1
    installation_state="swap-pending"
    if ! swap_install_paths "$staged_app" "$destination_app"; then
        rollback_app_installation || true
        echo "Die vorhandene und die neue App konnten nicht atomar getauscht werden." >&2
        exit 74
    fi
    installation_state="swapped"
else
    installation_state="install-pending"
    if ! move_install_path "$staged_app" "$destination_app"; then
        rollback_app_installation || true
        echo "Die neue App konnte nicht atomar installiert werden." >&2
        exit 74
    fi
    installation_state="installed-new"
fi

if [ ! -L "$destination_cli" ] && [ ! -e "$destination_cli" ]; then
    # Der Link entsteht zuerst unter einem eindeutigen Pfad im selben Verzeichnis.
    # Erst seine Geräte-/Inode-Identität wird gemerkt, dann folgt der atomare Move
    # ans öffentliche Ziel. Der Cleanup erkennt dadurch auch einen fremden Link,
    # der später mit demselben Zieltext an seine Stelle gesetzt wurde.
    cli_state="stage-pending"
    cli_link_status=0
    poormans_text_create_staged_cli_link_with_deferred_signals \
        || cli_link_status=$?
    if [ "$cli_link_status" -eq 130 ] || [ "$cli_link_status" -eq 143 ]; then
        exit "$cli_link_status"
    fi
    if [ "$cli_link_status" -ne 0 ]; then
        rollback_app_installation
        exit 74
    fi
    created_cli=1
    cli_state="move-pending"
    if ! move_install_path "$staged_cli" "$destination_cli"; then
        rollback_app_installation
        exit 74
    fi
    cli_state="installed"
fi

installation_valid=1
poormans_text_path_matches_identity "$destination_app" "$new_app_identity" \
    || installation_valid=0
"$script_directory/verify_bundle.sh" "$destination_app" --notarized || installation_valid=0
[ -L "$destination_cli" ] || installation_valid=0
[ "$(readlink "$destination_cli" 2>/dev/null || true)" = "$installed_cli" ] || installation_valid=0
if [ "$created_cli" -eq 1 ]; then
    poormans_text_path_matches_identity "$destination_cli" "$new_cli_identity" \
        || installation_valid=0
fi

installed_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$destination_app/Contents/Info.plist" 2>/dev/null || true)"
if [ "$("$destination_cli" --version 2>/dev/null || true)" != "Poor Man's Text $installed_version" ]; then
    installation_valid=0
fi
hash -r
if [ "$(command -v poormans-text 2>/dev/null || true)" != "$destination_cli" ]; then
    installation_valid=0
fi

if [ "$installation_valid" -ne 1 ]; then
    rollback_app_installation
    echo "Die installierte App/CLI-Kombination hat die Endprüfung nicht bestanden." >&2
    exit 65
fi

if [ "$had_existing_app" -eq 1 ] \
   && ! poormans_text_path_matches_identity "$staged_app" "$old_app_identity"; then
    # Diese Prüfung muss vor der Veröffentlichung liegen. Danach dürfte ein
    # Fehler kein sichtbares Release-Paar mehr neben einer bewusst nicht
    # zurückgerollten Installation hinterlassen.
    installation_state="backup-suspicious"
    created_cli=0
    echo "Die atomar gesicherte alte App hat unerwartet die Identität gewechselt: $staged_app" >&2
    echo "Die geprüfte neue App bleibt installiert: $destination_app; CLI: $destination_cli" >&2
    echo "Das verdächtige Backup bleibt unangetastet." >&2
    exit 73
fi

if [ "$make_dmg" -eq 1 ]; then
    # Letzter Schritt der Transaktion: Erst jetzt wird das Release-Paar sichtbar.
    # Scheitert das, wird die noch nicht endgültig übernommene Installation
    # zurückgerollt — sonst bliebe ein halber Release stehen.
    if ! publish_release_artifacts; then
        rollback_app_installation
        echo "Die Installation wurde zurückgenommen, weil das Release nicht veröffentlicht werden konnte." >&2
        exit 74
    fi
fi

if [ "$make_dmg" -eq 0 ]; then
    installation_state="committed"
    created_cli=0
fi
cleanup_installation || exit $?

if [ "$make_dmg" -eq 1 ]; then
    echo "INSTALL OK: $destination_app ($installed_version); CLI: $destination_cli; DMG: $dmg"
else
    echo "INSTALL OK: $destination_app ($installed_version); CLI: $destination_cli"
fi
