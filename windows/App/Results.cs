using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using Microsoft.Win32;

namespace PoorMansText;

public sealed partial class MainWindow
{
    private void RenderState()
    {
        dropContent.Children.Clear();
        if (lastRun == null)
            RenderIdle();
        else if (cancelled && results.Length == 0)
            RenderCancelled();
        else if (lastRun.Batch && results.Length > 0 && results.All(result => result.Input.Length > 0))
            RenderBatch();
        else if (results.FirstOrDefault() is { Ok: true } result)
            RenderSuccess(result);
        else if (results.FirstOrDefault() is { } failure)
            RenderFailure(failure);
        else
            RenderCancelled();

        if (openRejection != null)
            AddSpaced(dropContent, CenterText(openRejection, Appearance.WarningKey));
    }

    private void RenderIdle()
    {
        AddSpaced(dropContent, DocumentMark(isDrop: true));
        var title = Heading(T("Drop documents, spreadsheets, PDFs, images, or a folder here",
            "Dokumente, Tabellen, PDFs, Bilder oder einen Ordner hier ablegen"));
        title.TextWrapping = TextWrapping.NoWrap;
        var headline = new Viewbox { Child = title, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly };
        AddSpaced(dropContent, headline, 14);
        var summary = CenterText(T(
            "A new folder with Markdown and assets is created at the selected\ndestination. A dropped folder is searched for\nsupported documents.",
            "Am gewählten Ziel entsteht ein neuer Ordner mit Markdown und\nAnhängen. Abgelegte Ordner werden nach unterstützten\nDokumenten durchsucht."),
            Appearance.SecondaryKey, 13.5);
        summary.MaxWidth = 400;
        summary.LineHeight = 16;
        summary.LineStackingStrategy = LineStackingStrategy.BlockLineHeight;
        AddSpaced(dropContent, summary, 18);
        var choose = AsyncButton(T("Choose Document…", "Dokument auswählen…"), ChooseDocumentsAsync, "chooseDocuments");
        choose.IsDefault = true;
        var offer = CenterRow(choose, AsyncButton(T("Select Content…", "Inhalte auswählen…"),
            ChooseContentAsync, "selectionChoose"));
        MainActionRow(offer, large: true);
        AddSpaced(dropContent, offer, 16);
        var documentTools = CenterRow();
        AddReceiptTools(documentTools);
        if (documentTools.Children.Count > 0)
        {
            MainActionRow(documentTools, large: true);
            AddSpaced(dropContent, documentTools, 18);
        }
        var clipboard = new StackPanel();
        AddClipboardTools(clipboard);
        if (clipboard.Children.Count > 0)
            AddSpaced(dropContent, clipboard, 18);
    }

    private void RenderCancelled()
    {
        AddSpaced(dropContent, Heading(T("Conversion cancelled", "Umwandlung abgebrochen")));
        AddSpaced(dropContent, CenterRow(
            AsyncButton(T("Retry", "Erneut versuchen"), RetryAsync, "retryConversion"),
            ActionButton(T("Back", "Zurück"), Reset, "resetConversion")));
    }

    private string AssetSummary(int count) => count switch
    {
        0 => T("No asset files", "Keine Anhangsdateien"),
        1 => T("1 asset file", "1 Anhangsdatei"),
        _ => T($"{count} asset files", $"{count} Anhangsdateien"),
    };

    private void RenderSuccess(ConversionItem result)
    {
        AddSpaced(dropContent, ResultMark(true));
        AddSpaced(dropContent, Heading(T("Markdown created", "Markdown erstellt")), 19);
        var name = new TextBox
        {
            Text = Path.GetFileName(result.OutputDirectory), IsReadOnly = true, BorderThickness = new Thickness(0),
            Background = Brushes.Transparent, FontFamily = new FontFamily("Consolas"),
            HorizontalAlignment = HorizontalAlignment.Center, TextWrapping = TextWrapping.Wrap, Padding = new Thickness(0),
        };
        name.SetResourceReference(StyleProperty, "PmtOutputName");
        AutomationProperties.SetName(name, T("Output folder", "Ausgabeordner"));
        AddSpaced(dropContent, name, 18);
        AddSpaced(dropContent, CenterText(AssetSummary(result.AssetCount), Appearance.SecondaryKey), 18);
        AppendWarnings(dropContent, result.Warnings);
        var detail = new StackPanel();
        AddSpaced(dropContent, detail, 18);
        RenderResultActions(detail, result);
        var next = CenterRow(RevealButton(() => result),
            ActionButton(T("Convert Another", "Weiteres Dokument"), Reset, "resetConversion"));
        MainActionRow(next, large: true);
        AddSpaced(dropContent, next, 18);
    }

    private string ConversionMessage(string? error)
    {
        if (string.IsNullOrEmpty(error))
            return T("Conversion failed", "Konvertierung fehlgeschlagen");
        // Die CLI liefert das englische Diagnoseformat auch bei deutscher
        // Oberfläche. Pfade und unbekannte Werkzeugmeldungen bleiben erhalten.
        if (T("en", "de") != "de")
            return error;
        foreach (var (prefix, translation) in ConversionMessages)
            if (error.StartsWith(prefix, StringComparison.Ordinal))
                return translation + error[prefix.Length..];
        return error;
    }

    private static readonly (string Prefix, string Translation)[] ConversionMessages =
    [
        ("Unsupported input format: ", "Nicht unterstütztes Eingabeformat: "),
        ("Input does not exist: ", "Eingabe nicht vorhanden: "),
        ("Output already exists and will not be overwritten: ", "Die Ausgabe existiert bereits und wird nicht überschrieben: "),
        ("The output parent directory does not exist: ", "Der übergeordnete Ausgabeordner existiert nicht: "),
        ("The output directory must not be inside the source document: ", "Der Ausgabeordner darf nicht im Quelldokument liegen: "),
        ("The folder contains no supported documents: ", "Der Ordner enthält keine unterstützten Dokumente: "),
        ("The generated document contains an unsafe image reference: ", "Das erzeugte Dokument enthält einen unsicheren Bildverweis: "),
        ("File-system operation failed: ", "Dateisystemoperation fehlgeschlagen: "),
        ("The conversion tool exceeded its time limit.", "Das Konvertierungswerkzeug hat sein Zeitlimit überschritten."),
        ("Conversion cancelled.", "Konvertierung abgebrochen."),
        ("Pandoc was not found. Install Pandoc or pass --pandoc PATH.", "Pandoc wurde nicht gefunden. Installiere Pandoc oder gib --pandoc PFAD an."),
    ];

    private void RenderFailure(ConversionItem failure)
    {
        AddSpaced(dropContent, ResultMark(false));
        var retry = CenterRow(AsyncButton(T("Retry", "Erneut versuchen"), RetryAsync, "retryConversion"));
        if (lastRun is { Batch: false })
            retry.Children.Add(AsyncButton(T("Choose Another Name or Destination…", "Anderen Namen oder Zielordner wählen…"),
                ChooseAlternativeDestinationAsync, "alternativeDestination"));
        MainActionRow(retry);
        AddSpaced(dropContent, retry, 13);
        AddSpaced(dropContent, Heading(T("Conversion failed", "Konvertierung fehlgeschlagen")), 18);
        var message = new TextBox
        {
            Text = ConversionMessage(failure.Error), IsReadOnly = true, TextWrapping = TextWrapping.Wrap,
            Background = Brushes.Transparent, BorderThickness = new Thickness(0), TextAlignment = TextAlignment.Center,
            HorizontalAlignment = HorizontalAlignment.Center, MaxWidth = 430, MaxHeight = 120,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        };
        AutomationProperties.SetName(message, T("Conversion error", "Konvertierungsfehler"));
        message.SetResourceReference(ForegroundProperty, Appearance.SecondaryKey);
        message.Padding = new Thickness(0);
        message.MinHeight = 0;
        AddSpaced(dropContent, message, 16);
        var choose = AsyncButton(T("Choose Document…", "Dokument auswählen…"), ChooseDocumentsAsync, "chooseDocuments");
        choose.IsDefault = true;
        var next = CenterRow(choose, ActionButton(T("Back", "Zurück"), Reset, "resetConversion"));
        MainActionRow(next, large: true);
        AddSpaced(dropContent, next, 16);
    }

    private void RenderBatch()
    {
        int successes = results.Count(result => result.Ok);
        bool successful = successes == results.Length && !cancelled;
        AddSpaced(dropContent, successful ? ResultMark(true) : Glyph("\uE7BA", 46, Appearance.WarningKey));
        var title = cancelled
            ? T($"Conversion cancelled · {successes} of {results.Length} converted",
                $"Umwandlung abgebrochen · {successes} von {results.Length} umgewandelt")
            : !successful ? T($"{successes} of {results.Length} documents converted",
                $"{successes} von {results.Length} Dokumenten konvertiert")
            : successes == 1 ? T("Markdown created", "Markdown erstellt")
            : T($"{successes} documents converted", $"{successes} Dokumente konvertiert");
        AddSpaced(dropContent, Heading(title), 19);

        var list = new ListBox { MaxHeight = 170, MinHeight = 48, Padding = new Thickness(0),
            BorderThickness = new Thickness(0), Background = Brushes.Transparent };
        ScrollViewer.SetHorizontalScrollBarVisibility(list, ScrollBarVisibility.Disabled);
        AutomationProperties.SetAutomationId(list, "batchResults");
        AutomationProperties.SetName(list, T("Batch results", "Stapel-Ergebnisse"));
        foreach (var result in results)
        {
            var row = new DockPanel();
            var mark = new Viewbox { Width = 13, Height = 15, Child = ResultMark(result.Ok),
                VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 1, 8, 0) };
            row.Children.Add(mark);
            var lines = new StackPanel();
            lines.Children.Add(Text(Path.GetFileName(result.Input)));
            var description = result.Ok
                ? $"{Path.GetFileName(result.OutputDirectory)} · {AssetSummary(result.AssetCount)}" : ConversionMessage(result.Error);
            var summary = Text(description, result.Ok ? Appearance.SecondaryKey : Appearance.ErrorKey);
            summary.FontFamily = new FontFamily("Consolas");
            lines.Children.Add(summary);
            row.Children.Add(lines);
            var item = new ListBoxItem { Content = row, Tag = result, Padding = new Thickness(5, 5, 5, 5),
                Margin = new Thickness(0, 0, 0, 4), HorizontalAlignment = HorizontalAlignment.Left };
            if (!SystemParameters.HighContrast)
                item.SetResourceReference(StyleProperty, "PmtBatchItem");
            AutomationProperties.SetName(item, $"{Path.GetFileName(result.Input)}. {description}");
            list.Items.Add(item);
        }
        AddSpaced(dropContent, list, 16);

        if (successes < results.Length || cancelled)
            AddSpaced(dropContent, CenterRow(AsyncButton(T("Retry Failed Inputs", "Fehlgeschlagene Dateien erneut versuchen"),
                RetryAsync, "retryFailedInputs")));

        var details = new StackPanel();
        AddSpaced(dropContent, details);
        ConversionItem? selected = null;
        var reveal = RevealButton(() => selected);
        var next = CenterRow(reveal, ActionButton(T("Convert More", "Weitere Dokumente"), Reset, "resetConversion"));
        MainActionRow(next, large: true);
        AddSpaced(dropContent, next, 18);
        list.SelectionChanged += (_, _) =>
        {
            selected = (list.SelectedItem as ListBoxItem)?.Tag as ConversionItem;
            details.Children.Clear();
            if (selected is { Ok: true } result)
            {
                AppendWarnings(details, result.Warnings);
                RenderResultActions(details, result);
            }
            reveal.IsEnabled = selected?.Ok == true;
        };
        int first = Array.FindIndex(results, result => result.Ok);
        list.SelectedIndex = first >= 0 ? first : 0;
    }

    private void RenderResultActions(StackPanel panel, ConversionItem result)
    {
        var actions = new StackPanel();
        if (!HasCollectionDocuments(result))
        {
            BuildResultActions(actions, result, result.MarkdownFile!);
            AddSpaced(panel, actions);
            return;
        }

        AddSpaced(panel, Text(T("Collection documents", "Dokumente der Sammlung"), weight: FontWeights.SemiBold));
        string allName = T("Collection overview", "Übersicht der Sammlung");
        var search = new TextBox { MinHeight = 26, ToolTip = T("Filter by title", "Nach Titel filtern") };
        AutomationProperties.SetName(search, T("Filter collection documents", "Dokumente der Sammlung filtern"));
        AutomationProperties.SetAutomationId(search, "collectionSearch");
        AddSpaced(panel, search, 6);
        var documents = new ListBox { MaxHeight = 112, DisplayMemberPath = nameof(ConversionDocument.Title) };
        AutomationProperties.SetName(documents, T("Collection documents", "Dokumente der Sammlung"));
        AutomationProperties.SetAutomationId(documents, "collectionDocuments");
        AddSpaced(panel, documents, 6);
        AddSpaced(panel, actions, 8);
        var all = new ConversionDocument(0, allName, result.MarkdownFile!);
        documents.SelectionChanged += (_, _) =>
        {
            actions.Children.Clear();
            BuildResultActions(actions, result, (documents.SelectedItem as ConversionDocument ?? all).MarkdownFile);
        };
        void Filter()
        {
            var previous = documents.SelectedItem as ConversionDocument;
            documents.ItemsSource = result.Documents
                .Where(document => document.Title.Contains(search.Text, StringComparison.CurrentCultureIgnoreCase))
                .Prepend(all).ToArray();
            if (previous != null && documents.Items.Contains(previous))
                documents.SelectedItem = previous;
            else
                documents.SelectedIndex = 0;
        }
        search.TextChanged += (_, _) => Filter();
        Filter();
    }

    private static bool HasCollectionDocuments(ConversionItem result) =>
        result.Documents.Length > 1 || result.Documents is [var document]
        && !string.Equals(document.MarkdownFile, result.MarkdownFile, StringComparison.OrdinalIgnoreCase);

    private void BuildResultActions(StackPanel panel, ConversionItem result, string markdown)
    {
        var open = ActionButton(T("Open Markdown", "Markdown öffnen"), () => ShellOpen(markdown), "openMarkdown");
        var message = CenterText("", Appearance.SecondaryKey);
        message.Visibility = Visibility.Collapsed;
        AutomationProperties.SetLiveSetting(message, AutomationLiveSetting.Polite);
        var openInFastra = ActionButton(T("Open in Fastra", "In Fastra öffnen"),
            () => ShowFastraMessage(message, OpenMarkdownInFastra(markdown)), "openInFastra");
        var openRow = CenterRow(open, openInFastra);
        MainActionRow(openRow);
        panel.Children.Add(openRow);
        var report = result.ReportFile;
        var row = CenterRow(AsyncButton(T("Copy Markdown", "Markdown kopieren"),
            () => CopyMarkdownAsync(markdown), "copyMarkdown",
            T("Copies the entire selected Markdown file to the clipboard.",
                "Kopiert die gesamte ausgewählte Markdown-Datei in die Zwischenablage.")));
        AddResultTools(row, result, markdown);
        if (HasCollectionDocuments(result))
        {
            var compare = row.Children.Cast<UIElement>().FirstOrDefault(element => AutomationProperties.GetAutomationId(element) == "showComparison");
            if (compare != null)
                row.Children.Remove(compare);
        }
        if (report != null)
            row.Children.Add(ActionButton(T("Open Report", "Bericht öffnen"), () => ShellOpen(report), "openReport"));
        MainActionRow(row);
        AddSpaced(panel, row, 7);
        AddSpaced(panel, message, 8);
    }

    private static void ShowFastraMessage(TextBlock message, string? value)
    {
        message.Visibility = value == null ? Visibility.Collapsed : Visibility.Visible;
        Announce(message, value ?? "");
    }

    private string? OpenMarkdownInFastra(string markdown)
    {
        try
        {
            var executable = FindRegisteredFastra();
            if (executable == null)
                return T("Fastra is not installed. Install Fastra or use Open Markdown.",
                    "Fastra ist nicht installiert. Installiere Fastra oder nutze „Markdown öffnen“.");
            if (!Path.IsPathFullyQualified(markdown) || !File.Exists(markdown)
                || Path.GetExtension(markdown).ToLowerInvariant() is not (".md" or ".markdown"))
                return T("The result is unavailable.", "Das Ergebnis ist nicht verfügbar.");
            var start = new ProcessStartInfo
            {
                FileName = executable, WorkingDirectory = Path.GetDirectoryName(executable)!,
                UseShellExecute = false,
            };
            start.ArgumentList.Add(markdown);
            using var process = Process.Start(start);
            if (process != null)
                return null;
        }
        catch (Exception error) when (error is IOException or Win32Exception or InvalidOperationException
            or UnauthorizedAccessException or ArgumentException or System.Security.SecurityException)
        {
            Trace.TraceWarning(error.Message);
        }
        return T("The Markdown file could not be opened in Fastra.", "Die Markdown-Datei konnte nicht in Fastra geöffnet werden.");
    }

    private static string? FindRegisteredFastra()
    {
        const string appPath = @"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\Fastra.exe";
        foreach (var hive in new[] { RegistryHive.CurrentUser, RegistryHive.LocalMachine })
        foreach (var view in new[] { RegistryView.Registry64, RegistryView.Registry32 })
        {
            using var root = RegistryKey.OpenBaseKey(hive, view);
            using var key = root.OpenSubKey(appPath);
            if (key?.GetValue(null) is not string registered)
                continue;
            var candidate = registered.Trim();
            if (candidate.Length >= 2 && candidate[0] == '"' && candidate[^1] == '"')
                candidate = candidate[1..^1];
            // Ein App-Paths-Wert ist ein Dateipfad. UNC, Gerätepfade, Laufwerksfreigaben
            // und umgeleitete Pfadsegmente sind für diesen Programmstart ausgeschlossen.
            if (candidate.Length < 4 || !char.IsAsciiLetter(candidate[0]) || candidate[1] != ':'
                || candidate[2] is not ('\\' or '/') || candidate.Contains('"') || candidate.IndexOf(':', 2) >= 0
                || !Path.IsPathFullyQualified(candidate)
                || !string.Equals(Path.GetFileName(candidate), "Fastra.exe", StringComparison.OrdinalIgnoreCase))
                continue;
            string path = Path.GetFullPath(candidate);
            var drive = new DriveInfo(Path.GetPathRoot(path)!);
            if (drive.DriveType is not (DriveType.Fixed or DriveType.Removable or DriveType.Ram or DriveType.CDRom) || !File.Exists(path))
                continue;
            if (HasReparsePoint(path))
                continue;
            return path;
        }
        return null;
    }

    private static bool HasReparsePoint(string path)
    {
        for (string? segment = path; segment != null; segment = Path.GetDirectoryName(segment))
            if (File.GetAttributes(segment).HasFlag(FileAttributes.ReparsePoint))
                return true;
        return false;
    }

    private void AppendWarnings(StackPanel panel, string[] warnings)
    {
        if (warnings.Length == 0)
            return;
        var warningBox = new TextBox
        {
            Text = string.Join(Environment.NewLine, warnings), IsReadOnly = true, TextWrapping = TextWrapping.Wrap,
            BorderThickness = new Thickness(0), Background = Brushes.Transparent, MaxHeight = 110,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        };
        warningBox.SetResourceReference(ForegroundProperty, Appearance.WarningKey);
        AutomationProperties.SetName(warningBox, T("Conversion warnings", "Warnungen zur Umwandlung"));
        AddSpaced(panel, warningBox);
    }

    private Button RevealButton(Func<ConversionItem?> result)
    {
        var button = ActionButton(T("Show in Explorer", "Im Explorer anzeigen"), () =>
        {
            if (result()?.OutputDirectory is { } folder)
                ShellOpen(folder);
        }, "revealResult");
        button.IsDefault = true;
        return button;
    }

    internal void ShellOpen(string path)
    {
        try
        {
            if (!Path.IsPathFullyQualified(path) || !Directory.Exists(path)
                && !(File.Exists(path) && Path.GetExtension(path).ToLowerInvariant() is ".md" or ".markdown" or ".json"))
            {
                ShowError(T("The result is unavailable.", "Das Ergebnis ist nicht verfügbar."));
                return;
            }
            using var process = Process.Start(new ProcessStartInfo { FileName = path, UseShellExecute = true });
        }
        catch (Exception error) when (error is IOException or Win32Exception or InvalidOperationException)
        {
            ShowError(DescribeError(error));
        }
    }

    private async Task CopyMarkdownAsync(string path)
    {
        try
        {
            var text = await File.ReadAllTextAsync(path, Encoding.UTF8);
            Clipboard.SetText(text);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException
            or System.Runtime.InteropServices.ExternalException)
        {
            ShowError(DescribeError(error));
        }
    }

    private async Task RetryAsync()
    {
        if (!CanOpen || lastRun is not { } job)
            return;
        var updated = job with { Options = Options with { }, Profile = selectedProfile };
        if (!job.Batch)
        {
            await RunConversionAsync(updated);
            return;
        }
        var paths = results.Where(item => !item.Ok && item.Input.Length > 0)
            .Select(item => item.Input).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        await RunConversionAsync(updated, paths.Length == 0 ? null : paths,
            paths.Length == 0 ? null : results.Where(item => item.Ok).ToArray());
    }

    private async Task ChooseAlternativeDestinationAsync()
    {
        if (lastRun is not { Batch: false } job || !CanOpen)
            return;
        var picker = new OpenFolderDialog { Title = T("Choose an Output Location", "Ausgabeort auswählen") };
        if (picker.ShowDialog(this) != true)
            return;
        string? name = AskText(T("Output Folder Name", "Name des Ausgabeordners"),
            T("Name of the new folder", "Name des neuen Ordners"), OutputName(job.Inputs[0], Options.Textbundle),
            value => value.Length > 0 && value is not ("." or "..") && value == value.TrimEnd(' ', '.')
                && value.IndexOfAny(Path.GetInvalidFileNameChars()) < 0);
        if (name != null)
            await ConvertAsync(job.Inputs, job.Selection, Path.Combine(picker.FolderName, name), job.ImportCompleteDocument);
    }

    private void Reset()
    {
        lastRun = null;
        results = [];
        cancelled = false;
        openRejection = null;
        RenderState();
        if (root.Children[0] is ScrollViewer viewport)
            viewport.ScrollToTop();
    }
}
