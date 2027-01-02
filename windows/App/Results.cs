using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media;
using Microsoft.Win32;

namespace PoorMansText;

public sealed partial class MainWindow
{
    private void RenderState()
    {
        ShowDropPanel();
        dropContent.Children.Clear();
        if (lastRun == null)
            RenderIdle();
        else if (results.Length > 0)
            RenderResults();
        else
            RenderCancelled();

        if (openRejection != null && resultPanel == null)
            AddSpaced(dropContent, CenterText(openRejection, Appearance.WarningKey));
    }

    private Button ChooseFilesButton() => AsyncButton(T("Choose Files…", "Dateien auswählen…"),
        ChooseDocumentsAsync, "chooseDocuments", T("Choose one or more files to convert.", "Eine oder mehrere Dateien zum Umwandeln auswählen."));

    private void RenderIdle()
    {
        AddSpaced(dropContent, DocumentMark(isDrop: true));
        AddSpaced(dropContent, Heading(T("Drop files or a folder here", "Dateien oder Ordner hier ablegen")), 8);
        AddSpaced(dropContent, CenterText(T("Documents, tables, PDFs and images", "Dokumente, Tabellen, PDFs und Bilder"),
            Appearance.SecondaryKey), 6);
        var choose = ChooseFilesButton();
        choose.IsDefault = true;
        var offer = CenterRow(choose, AsyncButton(T("Choose Folder…", "Ordner auswählen…"), ChooseFolderAsync, "chooseFolder"),
            AsyncButton(T("Select Content…", "Inhalte auswählen…"), ChooseContentAsync, "selectionChoose",
                T("Select pages, sheets, slides or chapters.", "Seiten, Blätter, Folien oder Kapitel auswählen.")));
        MainActionRow(offer, large: true);
        choose.SetResourceReference(BackgroundProperty, Appearance.DropHighlightKey);
        AddSpaced(dropContent, offer, 12);
        var clipboard = new StackPanel();
        AddClipboardTools(clipboard);
        if (clipboard.Children.Count > 0)
            AddSpaced(dropContent, clipboard, 8);
    }

    private void RenderCancelled()
    {
        AddSpaced(dropContent, Heading(T("Conversion cancelled", "Umwandlung abgebrochen")));
        AddSpaced(dropContent, CenterRow(
            AsyncButton(T("Retry", "Erneut versuchen"), RetryAsync, "retryConversion"),
            ChooseFilesButton(), ActionButton(T("Back", "Zurück"), Reset, "resetConversion")));
    }

    private string AssetSummary(int count) => count switch
    {
        0 => T("No asset files", "Keine Anhangsdateien"),
        1 => T("1 asset file", "1 Anhangsdatei"),
        _ => T($"{count} asset files", $"{count} Anhangsdateien"),
    };

    private string ConversionMessage(string? error) =>
        string.IsNullOrEmpty(error) ? T("Conversion failed", "Konvertierung fehlgeschlagen") : error;

    private sealed record ResultRow(ConversionItem Item, string Name, string Status, string Type, long? SourceBytes)
    {
        public int Severity => !Item.Ok ? 2 : Item.Warnings.Length > 0 ? 1 : 0;
        public string Size => SourceBytes switch
        {
            null => "–",
            < 1024 => $"{SourceBytes:N0} B",
            < 1024 * 1024 => $"{SourceBytes / 1024d:N1} KiB",
            _ => $"{SourceBytes / (1024d * 1024):N1} MiB",
        };
    }

    private void RenderResults()
    {
        dropPanel.Visibility = Visibility.Collapsed;
        var surface = new Grid { Margin = new Thickness(0, 4, 0, 0) };
        surface.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        surface.RowDefinitions.Add(new RowDefinition());
        surface.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        workspace.Children.Add(surface);
        resultPanel = surface;

        int successful = results.Count(result => result.Ok);
        var title = Text(cancelled
            ? T($"Conversion cancelled · {successful} of {results.Length} converted",
                $"Umwandlung abgebrochen · {successful} von {results.Length} umgewandelt")
            : results.Length == 1
                ? successful == 1 ? T("Markdown created", "Markdown erstellt") : ConversionMessage(null)
                : T($"{successful} of {results.Length} documents converted",
                    $"{successful} von {results.Length} Dokumenten umgewandelt"), size: 15, weight: FontWeights.SemiBold);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level2);
        var header = new StackPanel { Margin = new Thickness(0, 0, 0, 8) };
        header.Children.Add(title);
        surface.Children.Add(header);

        var rows = results.Select(item =>
        {
            var name = item.Input.Length > 0 ? Path.GetFileName(item.Input) : T("Conversion job", "Auftrag");
            var status = !item.Ok ? T("Error", "Fehler") : item.Warnings.Length > 0 ? T("Notice", "Hinweis") : "OK";
            return new ResultRow(item, name, status, Path.GetExtension(item.Input).TrimStart('.').ToUpperInvariant(),
                ReadSourceSize(item));
        }).ToArray();
        var view = new ListCollectionView(rows);
        var search = Entry("", "resultSearch", T("Search by filename, type or diagnostic (Ctrl+F).",
            "Nach Dateiname, Typ oder Diagnose suchen (Strg+F)."));
        resultSearch = search;
        AutomationProperties.SetName(search, T("Search results", "Ergebnisse suchen"));
        var shown = Text("", Appearance.MutedKey, 11);
        AutomationProperties.SetAutomationId(shown, "resultCount");
        AutomationProperties.SetLiveSetting(shown, AutomationLiveSetting.Polite);
        int filter = -1;
        Action applyFilters = view.Refresh;
        var filters = Choice("resultFilter", "-1", value =>
        {
            filter = int.Parse(value, System.Globalization.CultureInfo.InvariantCulture);
            applyFilters();
        }, T("Show results by conversion status.", "Ergebnisse nach ihrem Status anzeigen."),
            ("-1", T("All", "Alle")), ("0", "OK"), ("1", T("Notices", "Hinweise")), ("2", T("Errors", "Fehler")));
        var searchToolbar = new DockPanel { Margin = new Thickness(0, 7, 0, 0) };
        DockPanel.SetDock(shown, Dock.Right);
        shown.Margin = new Thickness(10, 0, 0, 0);
        searchToolbar.Children.Add(shown);
        DockPanel.SetDock(filters, Dock.Right);
        filters.Margin = new Thickness(8, 0, 0, 0);
        AutomationProperties.SetName(filters, T("Result status filter", "Ergebnisstatus filtern"));
        searchToolbar.Children.Add(filters);
        searchToolbar.Children.Add(PreviewAppearance.Entry(search, T("Search results", "Ergebnisse suchen")));
        header.Children.Add(searchToolbar);

        var body = new Grid();
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(5, GridUnitType.Star), MinWidth = 294 });
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(4, GridUnitType.Star), MinWidth = 230 });
        Grid.SetRow(body, 1);
        surface.Children.Add(body);
        var list = new DataGrid
        {
            AutoGenerateColumns = false, IsReadOnly = true, CanUserAddRows = false, CanUserDeleteRows = false,
            SelectionUnit = DataGridSelectionUnit.FullRow, SelectionMode = DataGridSelectionMode.Extended,
            HeadersVisibility = DataGridHeadersVisibility.Column, GridLinesVisibility = DataGridGridLinesVisibility.Horizontal,
            ItemsSource = view, RowHeaderWidth = 0, MinRowHeight = 28, EnableRowVirtualization = true,
        };
        AutomationProperties.SetAutomationId(list, "batchResults");
        AutomationProperties.SetName(list, T("Conversion results", "Ergebnisse der Umwandlung"));
        list.Columns.Add(ResultColumn(T("Name", "Name"), nameof(ResultRow.Name), new DataGridLength(1, DataGridLengthUnitType.Star)));
        list.Columns.Add(ResultColumn(T("Status", "Status"), nameof(ResultRow.Status), 64, nameof(ResultRow.Severity)));
        list.Columns.Add(ResultColumn(T("Type", "Typ"), nameof(ResultRow.Type), 48));
        list.Columns.Add(ResultColumn(T("Size", "Größe"), nameof(ResultRow.Size), 75, nameof(ResultRow.SourceBytes)));
        body.Children.Add(list);

        var detail = new StackPanel { Margin = new Thickness(12, 0, 4, 0) };
        var detailScroll = new ScrollViewer
        {
            Content = detail, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
        Grid.SetColumn(detailScroll, 1);
        body.Children.Add(detailScroll);

        var next = CenterRow(ChooseFilesButton(),
            ActionButton(T("Convert Another", "Weiteres Dokument"), Reset, "resetConversion"));
        if (lastRun is { Batch: true } && (successful < results.Length || cancelled))
            next.Children.Add(AsyncButton(T("Retry All Failures", "Alle Fehler erneut versuchen"), RetryAsync, "retryFailedInputs"));
        next.Margin = new Thickness(0, 8, 0, 0);
        MainActionRow(next, large: true);
        Grid.SetRow(next, 2);
        surface.Children.Add(next);

        void RefreshDetail()
        {
            var selected = list.SelectedItems.Cast<ResultRow>().ToArray();
            detail.Children.Clear();
            if (selected is [var row])
                RenderResultDetail(detail, row);
            else if (selected.Length > 1)
            {
                AddSpaced(detail, Text(T($"{selected.Length} results selected", $"{selected.Length} Ergebnisse ausgewählt"),
                    weight: FontWeights.SemiBold));
                var failures = selected.Where(row => !row.Item.Ok).Select(row => row.Item).ToArray();
                if (failures.Length > 0)
                    AddSpaced(detail, AsyncButton(T("Retry Selected Failures", "Ausgewählte Fehler erneut versuchen"),
                        () => RetryResultsAsync(failures), "retrySelectedResults"));
            }
            else
                AddSpaced(detail, Text(T("Select a result to see its details.", "Wähle ein Ergebnis, um Details zu sehen."), Appearance.SecondaryKey));
            Announce(shown, $"{view.Count} / {rows.Length}");
        }

        view.Filter = value =>
        {
            var row = (ResultRow)value;
            string query = search.Text.Trim();
            return (filter < 0 || row.Severity == filter) && (query.Length == 0
                || new[] { row.Name, row.Type, row.Item.Error ?? "" }.Concat(row.Item.Warnings)
                    .Any(text => text.Contains(query, StringComparison.CurrentCultureIgnoreCase)));
        };
        ((System.Collections.Specialized.INotifyCollectionChanged)view).CollectionChanged += (_, _) => RefreshDetail();
        applyFilters = () =>
        {
            view.Refresh();
            if (list.SelectedItems.Count == 0 && view.Count > 0)
                list.SelectedIndex = 0;
        };
        search.TextChanged += (_, _) => applyFilters();
        list.SelectionChanged += (_, _) => RefreshDetail();
        list.SelectedItem = rows.FirstOrDefault(row => row.Item.Ok) ?? rows[0];
        RefreshDetail();
        list.PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Enter && list.SelectedItems.Count == 1
                && list.SelectedItem is ResultRow { Item: { Ok: true, MarkdownFile: { } path } } row)
            {
                e.Handled = true;
                ShowPreview(row.Item, path, false);
            }
        };
    }

    private static long? ReadSourceSize(ConversionItem result)
    {
        // Die geprüfte Quellidentität enthält Größe und Hash, wenn die
        // Quellzuordnung für die Umwandlung eingeschaltet war.
        var size = result.Json.Field("sourceIdentity").Field("byteCount");
        if (size.ValueKind == System.Text.Json.JsonValueKind.Number && size.TryGetInt64(out long bytes))
            return bytes;
        try { return result.Input.Length > 0 ? new FileInfo(result.Input).Length : null; }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException)
        {
            return null;
        }
    }

    private static DataGridTextColumn ResultColumn(string header, string binding, DataGridLength width, string? sort = null)
    {
        var style = new Style(typeof(TextBlock));
        style.Setters.Add(new Setter(TextBlock.TextTrimmingProperty, TextTrimming.CharacterEllipsis));
        style.Setters.Add(new Setter(TextBlock.VerticalAlignmentProperty, VerticalAlignment.Center));
        return new DataGridTextColumn
        {
            Header = header, Binding = new Binding(binding), Width = width,
            SortMemberPath = sort ?? binding, ElementStyle = style,
        };
    }

    private void RenderResultDetail(StackPanel detail, ResultRow row)
    {
        var result = row.Item;
        var name = Text(row.Name, size: 14, weight: FontWeights.SemiBold);
        name.ToolTip = result.Input;
        AddSpaced(detail, name);
        if (result.Ok)
        {
            var destination = Text(result.OutputDirectory!, Appearance.SecondaryKey, 12);
            destination.ToolTip = result.OutputDirectory;
            AddSpaced(detail, destination, 5);
            AddSpaced(detail, Text(AssetSummary(result.AssetCount), Appearance.SecondaryKey, 12), 4);
            AppendWarnings(detail, result.Warnings);
            AddSpaced(detail, RevealButton(() => result), 8);
            RenderResultActions(detail, result);
            return;
        }

        var error = new TextBox
        {
            Text = ConversionMessage(result.Error), IsReadOnly = true, TextWrapping = TextWrapping.Wrap,
            Background = Brushes.Transparent, BorderThickness = new Thickness(0),
        };
        error.SetResourceReference(ForegroundProperty, Appearance.ErrorKey);
        AutomationProperties.SetName(error, T("Conversion error", "Konvertierungsfehler"));
        AddSpaced(detail, error, 6);
        var recovery = new WrapPanel();
        string? hint = result.Json.String("recovery");
        if (hint == "destination" && result.Input.Length != 0)
            recovery.Children.Add(AsyncButton(T("Choose Another Output…", "Anderes Ziel wählen…"),
                () => ChooseAlternativeDestinationAsync(result), "alternativeDestination"));
        if (hint == "source")
            recovery.Children.Add(AsyncButton(T("Choose a Source…", "Quelldatei auswählen…"),
                ChooseDocumentsAsync, "chooseReplacementSource"));
        if (hint == "pandoc")
            recovery.Children.Add(AsyncButton(T("Check Tools…", "Werkzeuge prüfen…"), ShowToolsAsync, "checkResultTools"));
        recovery.Children.Add(AsyncButton(T("Retry", "Erneut versuchen"), () => RetryResultsAsync([result]), "retryConversion"));
        foreach (var button in recovery.Children.OfType<Button>())
            button.Margin = new Thickness(0, 4, 5, 0);
        AddSpaced(detail, recovery, 6);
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

    private Task RetryAsync() => RetryResultsAsync(results.Where(item => !item.Ok).ToArray());

    private async Task RetryResultsAsync(ConversionItem[] failures)
    {
        if (!CanOpen || lastRun is not { } job)
            return;
        var updated = job with { Options = Options with { }, Profile = selectedProfile };
        if (!ValidateJob(updated))
            return;
        if (!job.Batch)
        {
            await RunConversionAsync(updated);
            return;
        }

        var paths = failures.Where(item => item.Input.Length > 0)
            .Select(item => item.Input).Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        var retained = results.Where(item => !failures.Contains(item)).ToArray();
        await RunConversionAsync(updated, paths.Length == 0 ? null : paths,
            paths.Length == 0 ? null : retained);
    }

    private async Task ChooseAlternativeDestinationAsync(ConversionItem failed)
    {
        if (lastRun is not { } job || !CanOpen)
            return;
        var picker = new OpenFolderDialog { Title = T("Choose an Output Location", "Ausgabeort auswählen") };
        if (picker.ShowDialog(this) != true)
            return;
        string? name = AskText(T("Output Folder Name", "Name des Ausgabeordners"),
            T("Name of the new folder", "Name des neuen Ordners"), OutputName(failed.Input, Options.Textbundle),
            value => value.Length > 0 && value is not ("." or "..") && value == value.TrimEnd(' ', '.')
                && value.IndexOfAny(Path.GetInvalidFileNameChars()) < 0);
        if (name == null)
            return;
        var alternate = job with
        {
            Inputs = [failed.Input], Batch = false, Options = Options with { }, Profile = selectedProfile,
            ExactOutput = Path.Combine(picker.FolderName, name),
        };
        if (!ValidateJob(alternate))
            return;
        await RunConversionAsync(alternate, retained: results.Where(item => !ReferenceEquals(item, failed)).ToArray(),
            resultJob: job.Batch ? job : null, replacedResult: failed);
    }

    private void Reset()
    {
        lastRun = null;
        results = [];
        cancelled = false;
        openRejection = null;
        RenderState();
        var chooser = dropContent.Children.OfType<WrapPanel>()
            .SelectMany(row => row.Children.OfType<Button>())
            .FirstOrDefault(button => AutomationProperties.GetAutomationId(button) == "chooseDocuments");
        chooser?.Focus();
    }
}
