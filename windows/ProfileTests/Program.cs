using System.Diagnostics;
using System.IO.Compression;
using System.Text;
using System.Text.Json;
using PoorMansText;

if (args is ["--pause-only"])
{
    CheckBatchPausePipe();
    Console.WriteLine("Stapelsteuerung mit einzelnen Bytes und getrenntem Kanal geprüft.");
    return;
}

bool settingsOnly = args is ["--settings-only"] && OperatingSystem.IsWindows();
if (!settingsOnly && (args.Length != 1 || !File.Exists(args[0])))
    throw new ArgumentException("Pfad zur gebauten CLI angeben.");
var cli = settingsOnly ? "" : Path.GetFullPath(args[0]);
var root = Directory.CreateTempSubdirectory("pmt-profile-");
try
{
    if (settingsOnly)
    {
        CheckParallelSettings();
        Console.WriteLine("Parallele Einstellungen und Reservierung der Updatesuche geprüft.");
        return;
    }
    var defaults = new ConversionPreferences();
    var modified = new ConversionPreferences
    {
        Spreadsheet = "tsv", DocxChanges = "mark", ImageOcr = "off", PdfOcr = "off",
        OcrMethod = "structured", OcrLanguages = "de,en", PdfLayout = "legacy",
        RemoveHeaders = true, Dehyphenate = true, IncludeNotes = false, SourceMap = false,
        Report = true, Frontmatter = true, Textbundle = true, Jobs = 4, Destination = root.FullName,
    };
    foreach (var field in typeof(ConversionPreferences).GetProperties())
    {
        var single = defaults with { };
        field.SetValue(single, field.GetValue(modified));
        if (single == defaults || single.HasSameProfileOptions(defaults) != (field.Name is "Jobs" or "Destination"))
            throw new InvalidDataException($"Falsche Erkennung von Profiländerungen bei {field.Name}.");
    }

    Compare("Standard", defaults, modified);
    Compare("Büro", modified, defaults);
    CheckInputKinds();
    CheckJobErrors();
    CheckBatchPausePipe();
    if (OperatingSystem.IsWindows()) CheckParallelSettings();
    CheckConversionOverrides();
    Console.WriteLine("Profiländerungen, Profil-Rundläufe, Eingabearten und Optionen bei der Konvertierung geprüft.");
}
catch (Exception error)
{
    Console.Error.WriteLine(error.Message);
    Environment.ExitCode = 1;
}
finally { root.Delete(recursive: true); }

void Compare(string name, ConversionPreferences saved, ConversionPreferences current)
{
    Run(["--save-profile", name, .. saved.Arguments(profileOperation: true)]);
    var profile = Run(["--show-profile", name]).GetProperty("profile");
    var options = profile.GetProperty("options");
    var restored = current with { };
    restored.ApplyProfile(options);
    string languages = saved.OcrLanguages.Length == 0 ? "" : OperatingSystem.IsMacOS() ? "de-DE,en-US" : "deu,eng";
    var expected = saved with { Destination = current.Destination, Jobs = current.Jobs, OcrLanguages = languages };
    var updated = saved with { };
    var snapshot = updated.AcceptSavedProfile(options);
    if (restored != expected || !restored.HasSameProfileOptions(updated) || !snapshot.HasSameProfileOptions(updated))
        throw new InvalidDataException($"Beim Laden von {name} haben sich Optionen geändert. Ergebnis {restored}");
}

static void CheckBatchPausePipe()
{
    using var stream = new MemoryStream();
    var pause = new CliBatchPause();
    if (!pause.Request(true))
        throw new InvalidDataException("A pause requested before process startup was rejected.");
    pause.Attach(stream);
    if (!pause.Request(true) || !pause.Request(false) || !stream.ToArray().AsSpan().SequenceEqual("PR"u8))
        throw new InvalidDataException("The pipe did not receive exactly one pause byte and one resume byte.");
    pause.Detach();
    if (pause.Request(true) || !stream.ToArray().AsSpan().SequenceEqual("PR"u8))
        throw new InvalidDataException("A completed conversion still accepted commands.");

    using var unused = new MemoryStream();
    var cancelled = new CliBatchPause();
    cancelled.Request(true);
    cancelled.Detach();
    cancelled.Attach(unused);
    if (cancelled.Request(false) || unused.Length != 0)
        throw new InvalidDataException("A cancelled conversion attached a writable pipe.");
}

void CheckInputKinds()
{
    var package = root.CreateSubdirectory("Mail.MBOX").FullName;
    var rtfd = root.CreateSubdirectory("Text.rtfd").FullName;
    var folder = root.CreateSubdirectory("Dokumente").FullName;
    if (ConversionInput.IsBatch([package]) || ConversionInput.IsBatch([rtfd]) ||
        !ConversionInput.IsBatch([folder]) || !ConversionInput.IsBatch([package, rtfd]))
        throw new InvalidDataException("Ordnerpakete oder Stapel wurden falsch eingeordnet.");
    if (ConversionInput.OverviewOptions("Werte.CSV") is not (null, null) ||
        ConversionInput.OverviewOptions("Werte.tsv") is not (null, null) ||
        ConversionInput.OverviewOptions("Werte.XLSX") != ("--list-sheets", "--sheets"))
        throw new InvalidDataException("Inhaltsübersichten für Tabellen wurden falsch zugeordnet.");
}

void CheckConversionOverrides()
{
    string source = Path.Combine(root.FullName, "Kapitel.epub");
    WriteEpub(source);
    var selection = new ContentSelection("--epub-chapters", "2", [], null);
    var prefs = new ConversionPreferences { Report = true };
    var stored = prefs with { OcrLanguages = "de,en" };
    Run(["--save-profile", "Kapitel", "--profile-source", source,
        .. stored.Arguments(selection, profileOperation: true)]);

    if (prefs.Arguments(importCompleteDocument: true).Contains("--clear-profile-selection"))
        throw new InvalidDataException("Der Vollimport ohne Profil enthält ein unzulässiges CLI-Argument.");

    Check("gebunden", prefs.Arguments(applyProfile: true), hasFirst: false, hasSecond: true);
    Check("vollständig", prefs.Arguments(applyProfile: true, importCompleteDocument: true),
        hasFirst: true, hasSecond: true);
    Check("ausgewählt", prefs.Arguments(selection with { Positions = "1" }, applyProfile: true),
        hasFirst: true, hasSecond: false);

    void Check(string name, IEnumerable<string> arguments, bool hasFirst, bool hasSecond)
    {
        var result = Run(["--profile", "Kapitel", "--output", Path.Combine(root.FullName, name),
            .. arguments, "--", source]);
        string markdown = File.ReadAllText(result.GetProperty("markdownFile").GetString()!);
        if (markdown.Contains("ErsterMarker") != hasFirst || markdown.Contains("ZweiterMarker") != hasSecond)
            throw new InvalidDataException($"Falscher Kapitelumfang für {name}.");
        using var report = JsonDocument.Parse(File.ReadAllText(result.GetProperty("reportFile").GetString()!));
        if (report.RootElement.GetProperty("options").GetProperty("ocrLanguages").GetArrayLength() != 0)
            throw new InvalidDataException($"OCR-Sprachen aus dem Profil wurden für {name} nicht geleert.");
    }
}

static void WriteEpub(string path)
{
    using var archive = ZipFile.Open(path, ZipArchiveMode.Create);
    Add("mimetype", "application/epub+zip", CompressionLevel.NoCompression);
    Add("META-INF/container.xml", """
        <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
          <rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """);
    Add("book.opf", """
        <package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="id">test</dc:identifier><dc:title>Kapitel</dc:title><dc:language>de</dc:language>
          </metadata>
          <manifest>
            <item id="one" href="one.xhtml" media-type="application/xhtml+xml"/>
            <item id="two" href="two.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine><itemref idref="one"/><itemref idref="two"/></spine>
        </package>
        """);
    Add("one.xhtml", """
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Eins</title></head><body><p>ErsterMarker</p></body></html>
        """);
    Add("two.xhtml", """
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Zwei</title></head><body><p>ZweiterMarker</p></body></html>
        """);

    void Add(string name, string content, CompressionLevel compression = CompressionLevel.Optimal)
    {
        using var stream = archive.CreateEntry(name, compression).Open();
        stream.Write(Encoding.UTF8.GetBytes(content));
    }
}

JsonElement Run(string[] arguments)
{
    var start = new ProcessStartInfo(cli)
    {
        UseShellExecute = false, RedirectStandardOutput = true, StandardOutputEncoding = Encoding.UTF8,
        ArgumentList = { "--json", "--profiles-directory", root.FullName },
    };
    foreach (string argument in arguments)
        start.ArgumentList.Add(argument);
    using var process = Process.Start(start) ?? throw new IOException("CLI konnte nicht starten.");
    var output = process.StandardOutput.ReadToEnd();
    process.WaitForExit();
    if (process.ExitCode != 0)
        throw new InvalidDataException($"Profilaufruf fehlgeschlagen ({process.ExitCode}). {output}");
    using var result = JsonDocument.Parse(output);
    return result.RootElement.Clone();
}

void CheckJobErrors()
{
    var failure = JsonSerializer.SerializeToElement(new { ok = false, error = "Empty folder", displayError = "Leerer Ordner" });
    var job = ConversionItem.JobResult(failure, true, "Folder1", null, "Fallback");
    if (job is not [{ Ok: false, Input: "", Error: "Leerer Ordner" }])
        throw new InvalidDataException("Der Ordnerfehler wurde zum Dokumentfehler.");
    string[] pending = ["A.csv", "B.csv"];
    var retry = ConversionItem.JobResult(default, true, "Folder1", pending, "Disk full");
    if (!retry.Select(item => item.Input).SequenceEqual(pending) || retry.Any(item => item.Ok || item.Error != "Disk full"))
        throw new InvalidDataException("Offene Dokumente beim Wiederholen verloren.");
}

void CheckParallelSettings()
{
    Environment.SetEnvironmentVariable("PMT_SETTINGS_DIRECTORY", root.CreateSubdirectory("Settings").FullName);
    var first = Preferences.Load();
    var second = Preferences.Load();
    var stale = Preferences.Load();
    first.AutomaticUpdates = false;
    first.Language = "de";
    first.ProfileName = "Office";
    first.ProfileRevision = "revision";
    first.Conversion.OcrMethod = "accurate";
    first.Save();

    DateTimeOffset now = DateTimeOffset.UtcNow;
    if (second.ReserveUpdateCheck(automatic: true, () => now) || second.AutomaticUpdates)
        throw new InvalidDataException("Der abgeschaltete Startcheck wurde dennoch reserviert.");
    if (!second.ReserveUpdateCheck(automatic: false, () => now))
        throw new InvalidDataException("Die manuelle Updatesuche wurde abgelehnt.");
    stale.Appearance = "dark";
    stale.Save();
    var saved = Preferences.Load();
    if (saved.AutomaticUpdates || saved.LastUpdateCheckUtc != now || saved.Language != "de" ||
        saved.Appearance != "dark" || saved.ProfileName != "Office" ||
        saved.ProfileRevision != "revision" || saved.Conversion.OcrMethod != "accurate")
        throw new InvalidDataException("Eine andere Instanz hat unabhängige Einstellungen überschrieben.");

    saved.AutomaticUpdates = true;
    saved.Save();
    var earlierStart = Preferences.Load();
    var laterStart = Preferences.Load();
    DateTimeOffset next = now.AddDays(2);
    string settingsLock = Path.Combine(Preferences.SettingsDirectory, "settings.lock");
    DateTimeOffset ReadClockUnderLock(DateTimeOffset value)
    {
        try
        {
            using var unexpected = File.Open(settingsLock, FileMode.Open, FileAccess.ReadWrite, FileShare.None);
        }
        catch (IOException error) when ((error.HResult & 0xffff) == 32)
        {
            return value;
        }
        throw new InvalidDataException("Der Zeitpunkt wurde vor der Reservierung gelesen.");
    }
    if (!laterStart.ReserveUpdateCheck(automatic: true, () => ReadClockUnderLock(next)) ||
        earlierStart.ReserveUpdateCheck(automatic: true, () => ReadClockUnderLock(next.AddSeconds(1))) ||
        earlierStart.LastUpdateCheckUtc != next)
        throw new InvalidDataException("Der frühere Fensterstart hat den später reservierten Zeitpunkt überschrieben.");
    var another = earlierStart;

    saved.Conversion.OcrLanguages = "de";
    saved.Save();
    another.Conversion.Dehyphenate = true;
    another.Save();
    var merged = Preferences.Load();
    if (merged.Conversion.OcrLanguages != "de" || !merged.Conversion.Dehyphenate)
        throw new InvalidDataException("Unabhängige Konvertierungsoptionen wurden überschrieben.");

    foreach (bool profileFirst in new[] { false, true })
    {
        var baseline = Preferences.Load();
        baseline.ProfileName = null;
        baseline.ProfileRevision = null;
        baseline.ProfileHasDestination = false;
        baseline.Conversion.Destination = "Old";
        baseline.Save();

        var folder = Preferences.Load();
        var profile = Preferences.Load();
        folder.Conversion.Destination = "New";
        profile.ProfileName = "Portable";
        profile.ProfileRevision = "portable";
        profile.ProfileHasDestination = false;
        profile.Conversion.Spreadsheet = "tsv";
        if (profileFirst) { profile.Save(); folder.Save(); }
        else { folder.Save(); profile.Save(); }
        var portable = Preferences.Load();
        if (portable.ProfileName != "Portable" || portable.Conversion.Destination != "New" ||
            portable.Conversion.Spreadsheet != "tsv")
            throw new InvalidDataException("Die portable Profilwahl hat den unabhängigen Zielordner verloren.");

        folder = Preferences.Load();
        profile = Preferences.Load();
        folder.Conversion.Destination = "Return";
        profile.ProfileName = "Bound";
        profile.ProfileRevision = "bound";
        profile.ProfileHasDestination = true;
        profile.PreviousDestination = profile.Conversion.Destination;
        profile.Conversion.Destination = null;
        if (profileFirst) { profile.Save(); folder.Save(); }
        else { folder.Save(); profile.Save(); }
        var bound = Preferences.Load();
        if (bound.ProfileName != "Bound" || bound.Conversion.Destination != null ||
            bound.PreviousDestination != "Return")
            throw new InvalidDataException("Der Rücksprungordner und das gebundene Ziel wurden vermischt.");
    }

    string settings = Path.Combine(Preferences.SettingsDirectory, "settings.json");
    File.WriteAllText(settings, "{\"Conversion\":null}");
    var recovered = Preferences.Load();
    if (recovered.Conversion.Spreadsheet != "table")
        throw new InvalidDataException("Die leeren Konvertierungseinstellungen wurden nicht ersetzt.");
    File.WriteAllText(settings, "{\"Conversion\":null}");
    recovered.Conversion.PdfOcr = "off";
    recovered.Save();
    if (Preferences.Load().Conversion.PdfOcr != "off")
        throw new InvalidDataException("Die App konnte eine nachträglich leere Konfiguration nicht speichern.");

    using var locked = File.Open(settingsLock, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
    if (!recovered.ReserveUpdateCheck(automatic: false, () => DateTimeOffset.UtcNow))
        throw new InvalidDataException("Die manuelle Suche ist bei gesperrten Einstellungen ausgefallen.");
    try
    {
        recovered.ReserveUpdateCheck(automatic: true);
        throw new InvalidDataException("Die automatische Suche übersprang die Reservierung.");
    }
    catch (IOException error) when ((error.HResult & 0xffff) == 32) { }
}
