using System.IO;
using System.Text.Json;

namespace PoorMansText;

internal sealed record ConversionPreferences
{
    public string? Destination { get; set; }
    public string Spreadsheet { get; set; } = "table";
    public string DocxChanges { get; set; } = "accept";
    public string ImageOcr { get; set; } = "on";
    public string PdfOcr { get; set; } = "auto";
    public string OcrMethod { get; set; } = "standard";
    public string OcrLanguages { get; set; } = "";
    public string PdfLayout { get; set; } = "auto";
    public bool RemoveHeaders { get; set; }
    public bool Dehyphenate { get; set; }
    public bool IncludeNotes { get; set; } = true;
    public bool SourceMap { get; set; } = true;
    public bool Report { get; set; }
    public int Jobs { get; set; } = 1;
    public bool Frontmatter { get; set; }
    public bool Textbundle { get; set; }

    // Zielordner und Parallelität gehören zum Auftrag. Verglichen werden nur
    // die Optionen, die die CLI beim Speichern eines Profils tatsächlich erhält.
    internal bool HasSameProfileOptions(ConversionPreferences other) =>
        Arguments(profileOperation: true).SequenceEqual(other.Arguments(profileOperation: true));

    internal ConversionPreferences Merge(ConversionPreferences previous, ConversionPreferences current) =>
        this with
        {
            Spreadsheet = Spreadsheet != previous.Spreadsheet ? Spreadsheet : current.Spreadsheet,
            DocxChanges = DocxChanges != previous.DocxChanges ? DocxChanges : current.DocxChanges,
            ImageOcr = ImageOcr != previous.ImageOcr ? ImageOcr : current.ImageOcr,
            PdfOcr = PdfOcr != previous.PdfOcr ? PdfOcr : current.PdfOcr,
            OcrMethod = OcrMethod != previous.OcrMethod ? OcrMethod : current.OcrMethod,
            OcrLanguages = OcrLanguages != previous.OcrLanguages ? OcrLanguages : current.OcrLanguages,
            PdfLayout = PdfLayout != previous.PdfLayout ? PdfLayout : current.PdfLayout,
            RemoveHeaders = RemoveHeaders != previous.RemoveHeaders ? RemoveHeaders : current.RemoveHeaders,
            Dehyphenate = Dehyphenate != previous.Dehyphenate ? Dehyphenate : current.Dehyphenate,
            IncludeNotes = IncludeNotes != previous.IncludeNotes ? IncludeNotes : current.IncludeNotes,
            SourceMap = SourceMap != previous.SourceMap ? SourceMap : current.SourceMap,
            Report = Report != previous.Report ? Report : current.Report,
            Frontmatter = Frontmatter != previous.Frontmatter ? Frontmatter : current.Frontmatter,
            Textbundle = Textbundle != previous.Textbundle ? Textbundle : current.Textbundle,
        };

    internal ConversionPreferences AcceptSavedProfile(JsonElement options)
    {
        var stored = this with { };
        stored.ApplyProfile(options);
        // Die CLI löst z. B. de,en in die installierten Modellnamen auf.
        // Beim nächsten Start muss der Vergleich denselben Stand vorfinden.
        OcrLanguages = stored.OcrLanguages;
        return stored;
    }

    internal IEnumerable<string> Arguments(ContentSelection? selection = null, bool profileOperation = false,
        bool applyProfile = false, bool importCompleteDocument = false)
    {
        // Normales Öffnen behält die Profilbindung. Eine neue Auswahl oder
        // der ausdrücklich gewählte Vollimport ersetzt sie für diesen Lauf.
        if (applyProfile && (selection != null || importCompleteDocument))
            yield return "--clear-profile-selection";
        yield return "--spreadsheet-format";
        yield return Spreadsheet;
        yield return "--docx-changes";
        yield return DocxChanges;
        yield return "--image-ocr";
        yield return ImageOcr;
        yield return "--pdf-ocr";
        yield return PdfOcr;
        yield return "--ocr-method";
        yield return OcrMethod;
        if (!string.IsNullOrWhiteSpace(OcrLanguages))
        {
            yield return "--ocr-language";
            yield return OcrLanguages;
        }
        else if (profileOperation || applyProfile)
            yield return "--ocr-language=";
        yield return "--pdf-layout";
        yield return PdfLayout;
        yield return RemoveHeaders ? "--pdf-remove-headers-footers" : "--no-pdf-remove-headers-footers";
        yield return Dehyphenate ? "--pdf-dehyphenate" : "--no-pdf-dehyphenate";
        yield return "--default-notes";
        yield return (selection?.IncludeNotes ?? IncludeNotes) ? "on" : "off";
        yield return SourceMap ? "--source-map" : "--no-source-map";
        yield return Report ? "--report" : "--no-report";
        yield return Frontmatter ? "--frontmatter" : "--no-frontmatter";
        yield return Textbundle ? "--textbundle" : "--markdown-folder";
        if (!profileOperation)
        {
            yield return "--jobs";
            yield return Jobs == 0 ? "auto" : Math.Clamp(Jobs, 1, 4).ToString(System.Globalization.CultureInfo.InvariantCulture);
        }
        if (selection != null)
            foreach (var argument in selection.Arguments())
                yield return argument;
    }

    internal void ApplyProfile(JsonElement options)
    {
        Spreadsheet = options.String("spreadsheetRendering") == "tabSeparated" ? "tsv" : "table";
        DocxChanges = options.String("docxChangeMode") ?? "accept";
        ImageOcr = options.String("imageTextRecognition") == "disabled" ? "off" : "on";
        PdfOcr = options.String("pdfTextRecognition") ?? "auto";
        OcrMethod = options.String("ocrMethod") ?? "standard";
        OcrLanguages = string.Join(",", options.Array("ocrLanguages").Select(value => value.AsString()).OfType<string>());
        PdfLayout = options.String("pdfLayout") ?? "auto";
        RemoveHeaders = options.IsTrue("pdfRemoveHeadersFooters");
        Dehyphenate = options.IsTrue("pdfDehyphenate");
        IncludeNotes = !options.IsFalse("presentationIncludeNotes");
        SourceMap = options.IsTrue("sourceMapping");
        Report = options.IsTrue("conversionReport");
        Frontmatter = options.IsTrue("frontmatter");
        Textbundle = options.String("outputLayout") == "textbundle";
    }
}

internal sealed record Preferences
{
    internal static readonly string SettingsDirectory = GetSettingsDirectory();

    private static string GetSettingsDirectory()
    {
        var path = Environment.GetEnvironmentVariable("PMT_SETTINGS_DIRECTORY");
        if (string.IsNullOrEmpty(path))
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PoorMansText");
        if (!Path.IsPathFullyQualified(path) || path.Length < 4 || !char.IsAsciiLetter(path[0]) ||
            path[1] != ':' || path[2] != Path.DirectorySeparatorChar || path.AsSpan(2).Contains(':'))
            throw new InvalidDataException("PMT_SETTINGS_DIRECTORY must be an absolute local path.");
        var directory = new DirectoryInfo(path);
        if (directory.Parent == null || new DriveInfo(directory.Root.FullName).DriveType != DriveType.Fixed)
            throw new InvalidDataException("PMT_SETTINGS_DIRECTORY requires a local subdirectory.");
        for (var item = directory; item != null; item = item.Parent)
            if (item.Exists && item.Attributes.HasFlag(FileAttributes.ReparsePoint))
                throw new InvalidDataException("PMT_SETTINGS_DIRECTORY cannot traverse a reparse point.");
        return directory.FullName;
    }
    internal static readonly string ProfilesDirectory = Path.Combine(SettingsDirectory, "Profiles");
    private static readonly string FileName = Path.Combine(SettingsDirectory, "settings.json");

    public string Language { get; set; } = "system";
    public string Appearance { get; set; } = "system";
    private Preferences? saved;
    public bool AutomaticUpdates { get; set; } = true;
    public DateTimeOffset LastUpdateCheckUtc { get; set; }
    public bool OptionsExpanded { get; set; }
    public bool ReviewBatch { get; set; }
    public ConversionPreferences Conversion { get; set; } = new();
    public string? ProfileName { get; set; }
    public string? ProfileRevision { get; set; }
    public string? PreviousDestination { get; set; }
    public bool? ProfileHasDestination { get; set; }

    internal static Preferences Load()
    {
        try { return ReadSettings(); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or JsonException)
        {
            System.Diagnostics.Trace.TraceWarning(error.Message);
            return new();
        }
    }

    private static Preferences ReadSettings()
    {
        if (!File.Exists(FileName) || new FileInfo(FileName).Length > 64 * 1024) return new();
        using var stream = File.Open(FileName, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
        var settings = JsonSerializer.Deserialize<Preferences>(stream) ?? new();
        settings.Conversion ??= new();
        settings.RememberSettings();
        return settings;
    }

    private void RememberSettings() => saved = this with { saved = null, Conversion = Conversion with { } };

    private bool BoundDestination => ProfileName != null && (ProfileHasDestination ?? PreviousDestination != null);
    private string? NormalDestination => BoundDestination ? PreviousDestination : Conversion.Destination;
    private (string? Name, string? Revision, bool BoundDestination) Profile =>
        (ProfileName, ProfileRevision, BoundDestination);

    private static FileStream LockSettings()
    {
        Directory.CreateDirectory(SettingsDirectory);
        var path = Path.Combine(SettingsDirectory, "settings.lock");
        for (int attempt = 0; ; attempt++)
        {
            try { return File.Open(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
            catch (IOException error) when ((error.HResult & 0xffff) == 32 && attempt < 50) { Thread.Sleep(10); }
        }
    }

    internal void Save()
    {
        using var guard = LockSettings();
        var current = ReadForWrite();
        var previous = saved ?? new Preferences();
        bool profileChanged = Profile != previous.Profile;
        bool sameProfile = current.Profile == previous.Profile;
        var source = profileChanged ? this : current;
        var profile = source.Profile;
        var conversion = profileChanged ? Conversion
            : !sameProfile ? current.Conversion
            : Conversion.Merge(previous.Conversion, current.Conversion);
        // Die normale Zielwahl lebt bei einem gebundenen Profil im
        // Rücksprungordner. Die temporäre Überschreibung gehört zur Bindung.
        string? normalDestination = NormalDestination != previous.NormalDestination
            ? NormalDestination : current.NormalDestination;
        string? destination = profile.BoundDestination
            ? !profileChanged && sameProfile && Conversion.Destination != previous.Conversion.Destination
                ? Conversion.Destination : source.Conversion.Destination
            : normalDestination;
        int jobs = Conversion.Jobs != previous.Conversion.Jobs ? Conversion.Jobs : current.Conversion.Jobs;
        WriteSettings(current with
        {
            AutomaticUpdates = AutomaticUpdates != previous.AutomaticUpdates ? AutomaticUpdates : current.AutomaticUpdates,
            LastUpdateCheckUtc = LastUpdateCheckUtc != previous.LastUpdateCheckUtc ? LastUpdateCheckUtc : current.LastUpdateCheckUtc,
            Language = Language != previous.Language ? Language : current.Language,
            Appearance = Appearance != previous.Appearance ? Appearance : current.Appearance,
            OptionsExpanded = OptionsExpanded != previous.OptionsExpanded ? OptionsExpanded : current.OptionsExpanded,
            ReviewBatch = ReviewBatch != previous.ReviewBatch ? ReviewBatch : current.ReviewBatch,
            ProfileName = profile.Name,
            ProfileRevision = profile.Revision,
            ProfileHasDestination = profile.BoundDestination,
            PreviousDestination = profile.BoundDestination ? normalDestination : null,
            Conversion = conversion with { Destination = destination, Jobs = jobs },
        });
        RememberSettings();
    }

    internal bool ReserveUpdateCheck(bool automatic, Func<DateTimeOffset>? clock = null)
    {
        try { return ReserveUpdateCheckCore(automatic, clock); }
        catch (Exception error) when (!automatic && error is (IOException or UnauthorizedAccessException))
        {
            // Der manuelle Abruf bleibt möglich, auch wenn der lokale
            // Zeitstempel gerade nicht geschrieben werden kann.
            System.Diagnostics.Trace.TraceWarning(error.Message);
            return true;
        }
    }

    private bool ReserveUpdateCheckCore(bool automatic, Func<DateTimeOffset>? clock)
    {
        using var guard = LockSettings();
        var now = clock?.Invoke() ?? DateTimeOffset.UtcNow;
        var current = ReadForWrite();
        bool due = !automatic || current.AutomaticUpdates &&
            (current.LastUpdateCheckUtc > now || now - current.LastUpdateCheckUtc >= TimeSpan.FromDays(1));
        if (due)
        {
            current.LastUpdateCheckUtc = now;
            WriteSettings(current);
        }
        AutomaticUpdates = current.AutomaticUpdates;
        LastUpdateCheckUtc = current.LastUpdateCheckUtc;
        saved = (saved ?? new Preferences()) with
        {
            AutomaticUpdates = current.AutomaticUpdates,
            LastUpdateCheckUtc = current.LastUpdateCheckUtc,
        };
        return due;
    }

    private static Preferences ReadForWrite()
    {
        try { return ReadSettings(); }
        catch (JsonException) { return new(); }
    }

    private static void WriteSettings(Preferences snapshot)
    {
        var temporary = Path.Combine(SettingsDirectory, $"settings-{Guid.NewGuid():N}.tmp");
        try
        {
            using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                JsonSerializer.Serialize(stream, snapshot);
            File.Move(temporary, FileName, overwrite: true);
        }
        finally
        {
            if (File.Exists(temporary))
                File.Delete(temporary);
        }
    }
}

internal static class ConversionInput
{
    internal static bool IsBatch(IReadOnlyList<string> paths) => paths.Count > 1 ||
        Directory.Exists(paths[0]) && Path.GetExtension(paths[0]).ToLowerInvariant() is not (".rtfd" or ".mbox");

    internal static (string? Overview, string? Selection) OverviewOptions(string path) =>
        Path.GetExtension(path).ToLowerInvariant() switch
        {
            ".pdf" => ("--list-pages", "--pdf-pages"),
            ".xlsx" or ".xlsm" or ".xltx" or ".xltm" or ".ods" or ".xls" => ("--list-sheets", "--sheets"),
            ".pptx" or ".pptm" or ".potx" or ".odp" => ("--list-slides", "--slides"),
            ".epub" => ("--list-chapters", "--epub-chapters"),
            _ => (null, null),
        };
}

internal sealed record ContentSelection(string Option, string Positions, string[] CellRanges, bool? IncludeNotes)
{
    internal JsonElement SourceIdentity { get; init; }
    internal IEnumerable<string> Arguments()
    {
        if (Positions.Length != 0)
        {
            yield return Option;
            yield return Positions;
        }
        foreach (var range in CellRanges)
        {
            yield return "--cell-range";
            yield return range;
        }
    }
}
