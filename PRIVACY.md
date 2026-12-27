# Privacy / Datenschutz

## English

Poor Man's Text processes the documents selected by the user entirely on the
local computer. The app has no account system, telemetry, analytics, advertising, or
crash-reporting service and does not transmit documents or usage data to the
project owner.

The Windows packages include Pandoc and local OCR. Settings, profiles and
the WebView2 data folder are stored under `%LOCALAPPDATA%\PoorMansText`.
The preview serves local content to a private WebView2 session and blocks
external document resources. The installed Windows app checks GitHub Releases for a signed update manifest
on startup, once a day by default. Turn off automatic checks or check manually
in the File menu (F10). The last check time is stored locally. Setup downloads
require confirmation. GitHub and its download servers receive the IP address
and standard request data. The installer name identifies the target architecture.
The portable app and CLI do not check for updates.

On macOS, conversion invokes the local text system and a locally installed Pandoc
executable. Pandoc is not bundled. The decision not to show the optional CLI
installation offer again is stored only as a local app preference.

On macOS, update checks and downloads use Sparkle. It fetches a signed feed from
`https://danielmuellerir.github.io/poormans_text/appcast.xml` and, only after
the user agrees, downloads the disk image from `github.com`. GitHub as the host
of both receives the data an HTTP request carries anyway, in particular the IP
address. No profile of the Mac is transmitted: Sparkle's optional hardware and
system profiling is switched off. Automatic checks can be turned off in Terminal
with `defaults write org.poormanstext.PoorMansText SUEnableAutomaticChecks -bool NO`;
the "Check for Updates …" menu item then still works on demand.

On Linux, conversion uses local tools. Package installation and updates use
the selected distribution channel or package manager.

An explicitly requested Pandoc installation on macOS starts Homebrew, which contacts
its package and download servers. Document contents are not passed to that
installation. Conversion itself does not load remote document resources.

Installing or downloading the app, Pandoc, or source code may be subject to the
separate privacy practices of the chosen distribution platform or package
manager.

## Deutsch

Poor Man's Text verarbeitet die vom Nutzer ausgewählten Dokumente vollständig
auf dem lokalen Rechner. Die App enthält weder Benutzerkonten noch Telemetrie,
Analyse, Werbung oder einen Crash-Reporting-Dienst und überträgt weder Dokumente
noch Nutzungsdaten an den Projektinhaber.

Die Windows-Pakete enthalten Pandoc und lokale Texterkennung. Einstellungen,
Profile und der Datenordner von WebView2 liegen unter `%LOCALAPPDATA%\PoorMansText`.
Die Vorschau stellt lokale Inhalte in einer privaten WebView2-Sitzung bereit
und sperrt externe Dokumentressourcen. Die installierte Windows-App ruft beim Start
standardmäßig einmal täglich signierte Updateinformationen von GitHub Releases ab.
Im Menü Datei (F10) lässt sich die Suche abschalten oder manuell starten.
Die App speichert den letzten Prüfzeitpunkt lokal. Sie lädt das Setup nach
Bestätigung herunter. GitHub und seine Downloadserver erhalten die IP-Adresse
und übliche Anfragedaten. Der Dateiname des Setups enthält die Zielarchitektur.
Portable App und CLI suchen nicht nach Updates.

Auf dem Mac ruft die Konvertierung das lokale Textsystem und eine lokal installierte
Pandoc-Datei auf. Pandoc wird nicht mitgeliefert. Die Entscheidung, das optionale
CLI-Installationsangebot nicht erneut anzuzeigen, wird nur als lokale
App-Einstellung gespeichert.

Für Update-Suche und Downloads verwendet die Mac-App Sparkle.
Sie lädt dazu einen signierten Feed von
`https://danielmuellerir.github.io/poormans_text/appcast.xml` und — erst nach
Zustimmung — das Image von `github.com`. GitHub als Betreiber beider Adressen
erhält dabei die Daten, die eine HTTP-Anfrage ohnehin mitbringt, insbesondere
die IP-Adresse. Ein Profil des Macs wird nicht übertragen: Sparkles optionale
Hardware- und Systemprofilierung ist abgeschaltet. Die selbsttätige Suche lässt
sich im Terminal mit
`defaults write org.poormanstext.PoorMansText SUEnableAutomaticChecks -bool NO`
abschalten; der Menüpunkt „Check for Updates …" funktioniert dann weiterhin auf
Wunsch.

Unter Linux verwendet die Konvertierung lokale Werkzeuge. Installation und
Updates laufen über den gewählten Paketkanal oder die Paketverwaltung.

Eine ausdrücklich angeforderte Pandoc-Installation unter macOS startet Homebrew und dessen
Zugriffe auf Paket- und Downloadserver. Dokumentinhalte werden dieser Installation
nicht übergeben. Die Konvertierung lädt keine entfernten Dokumentressourcen.

Für Installation oder Download der App, von Pandoc oder des Quellcodes können
die getrennten Datenschutzbedingungen der gewählten Plattform oder
Paketverwaltung gelten.
