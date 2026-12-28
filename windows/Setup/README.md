# Windows setup

The setup runs for the current Windows user with no elevation. It contains the complete application ZIP and needs no network connection. The installed app checks GitHub for a signed manifest daily at startup. Press F10 and open File to disable automatic checks or check manually. You confirm each download and installation. You can also run a newer setup manually. Use **Installed apps** or the registered uninstall command to remove it. Installation and updates keep your settings, your documents, and any added or changed files. Unchanged files from the previous release are removed after the new version is installed. A file in use may be removed on a later setup run.

Start menu, **Open with**, **Send to**, and a PowerShell command-line shortcut are optional. The PowerShell shortcut adds the program directory to the PATH of that shell session. File defaults, the global PATH, and other apps’ registrations are left alone.

For a portable copy, extract the release ZIP into an empty directory and launch `PoorMansText.exe` or `poormans-text.exe`. To update, extract the new ZIP into a separate empty directory and launch the new copy. Portable use requires no setup, Explorer registrations, or shortcuts.

## Windows-Setup

Das Setup läuft für das aktuelle Windows-Konto ohne Administratorrechte. Es enthält das vollständige Programmpaket und braucht keine Netzwerkverbindung. Die installierte App prüft beim Start einmal täglich signierte Updateinformationen auf GitHub. Unter F10 → Datei können Sie die Suche abschalten oder manuell starten. Download und Installation erfordern Ihre Bestätigung. Sie können auch ein neueres Setup selbst starten. Die Deinstallation finden Sie unter **Installierte Apps**. Ihre Einstellungen, Dokumente und ergänzten oder geänderten Dateien bleiben erhalten. Sobald die neue Oberfläche angezeigt wurde und ihre CLI antwortet, entfernt der Start über eine installierte Verknüpfung unveränderte Programmdateien früherer Versionen. Dateien in Benutzung werden beim nächsten solchen Start erneut geprüft. Der installierte Setup-Manager behält das Programmpaket, damit eine Reparatur oder Änderung der Integrationen auch offline möglich bleibt.

Startmenü, **Öffnen mit**, **Senden an** und eine PowerShell-Verknüpfung sind wählbar. PowerShell erhält den Programmpfad nur für die gestartete Sitzung. Windows-Standardprogramme, der globale PATH und Einträge anderer Anwendungen bleiben erhalten.

Für die portable Version entpacken Sie das ZIP in einen leeren Ordner und starten `PoorMansText.exe` oder `poormans-text.exe`. Entpacken Sie ein Update in einen eigenen leeren Ordner und verwenden Sie die neue Kopie. Die portable Version braucht kein Setup und registriert keine Explorer-Einträge oder Verknüpfungen.

## Build and verification

Publish the setup with the same bundle ZIP distributed as the portable download. The bundle ZIP contains the two application executables at its root and all their runtime files.

```powershell
dotnet publish windows/Setup/PoorMansText.Setup.csproj -c Release -r win-arm64 --self-contained true -p:PayloadZip=C:\build\PoorMansText-portable.zip -p:ProductVersion=1.2.3 -o C:\build\setup
```

Use `win-x64` for the x64 bundle. The resulting program is `PoorMansText.Setup.exe`. Publish a second setup with a higher version for the upgrade test, then run in a disposable Windows user account.

```powershell
windows/Setup/Test-Setup.ps1 -Setup C:\build\v1\PoorMansText.Setup.exe -Upgrade C:\build\v2\PoorMansText.Setup.exe
```

`install --silent` accepts `--start-menu`, `--open-with`, `--send-to`, and `--cli-shortcut`. Prefix an option with `no-` to remove that integration. Omitting options on first install creates no optional integrations. Omitting an option on update preserves its previous selection. Use `--lang de` or `--lang en` with either command. The registered uninstaller accepts `uninstall --silent`. Exit code 2 means that removal is pending. The registered uninstaller can only remove its own executable after it exits. Close the setup window if it is open. If the uninstall entry remains after the relevant programs have been closed, run the uninstaller again.

Rückgabecode 2 bedeutet, dass die Entfernung noch aussteht. Der registrierte Deinstaller kann seine eigene Programmdatei erst nach Prozessende entfernen. Schließen Sie gegebenenfalls das Setup-Fenster. Wenn der Deinstallationseintrag nach dem Schließen der betroffenen Programme weiterhin vorhanden ist, starten Sie die Deinstallation erneut.
