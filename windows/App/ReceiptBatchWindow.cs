using System.IO;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using Microsoft.Win32;

namespace PoorMansText;

internal sealed class ReceiptBatchWindow : ReceiptWindow
{
    private static readonly Regex ProgressLine = new(@"^\[(\d+)/(\d+)\] (.*)$", RegexOptions.CultureInvariant);
    private readonly List<string> inputs = [];
    private readonly Dictionary<string, ReceiptBatchResult> items = new(StringComparer.OrdinalIgnoreCase);
    private readonly TextBlock maskTitle;
    private readonly TextBlock maskDescription;
    private readonly TextBlock destination;
    private readonly TextBlock progressText;
    private readonly ProgressBar progress;
    private readonly ListBox list;
    private readonly StackPanel empty;
    private readonly FrameworkElement dropHint;
    private readonly DockPanel destinationRow;
    private readonly Border dropArea;
    private readonly Button chooseMask;
    private readonly Button chooseFiles;
    private readonly Button chooseFolder;
    private readonly Button apply;
    private readonly Button exportCsv;
    private readonly Button revealCsv;
    private readonly Button cancel;
    private readonly RadioButton beside;
    private readonly RadioButton custom;
    private ReceiptMask? mask;
    private string? maskPath;
    private string? outputDirectory;
    private string? publishedCsv;
    private CancellationTokenSource? active;
    private bool closing;
    private bool switchingDestination;

    internal ReceiptBatchWindow(MainWindow main) : base(main)
    {
        Title = T("Apply Mask", "Maske anwenden");
        Width = 810;
        Height = 580;
        MinWidth = 630;
        MinHeight = 460;
        AutomationProperties.SetAutomationId(this, "receiptBatchWindow");
        var panel = new DockPanel { Margin = new Thickness(20) };
        Content = panel;
        var header = new StackPanel();
        KeyboardNavigation.SetTabIndex(header, 0);
        KeyboardNavigation.SetTabNavigation(header, KeyboardNavigationMode.Local);
        DockPanel.SetDock(header, Dock.Top);
        panel.Children.Add(header);
        var maskPanel = new DockPanel { Margin = new Thickness(0, 4, 0, 0) };
        chooseMask = AsyncButton(T("Choose Mask…", "Maske auswählen…"), ChooseMaskAsync, "receiptBatchChooseMask",
            T("Uses a saved extraction mask for every PDF in the list.", "Verwendet eine gespeicherte Extraktionsmaske für jedes PDF in der Liste."));
        DockPanel.SetDock(chooseMask, Dock.Right);
        maskPanel.Children.Add(chooseMask);
        var meta = new StackPanel();
        maskTitle = Text("", Appearance.SecondaryKey);
        meta.Children.Add(maskTitle);
        maskDescription = Text("", Appearance.SecondaryKey, 11);
        meta.Children.Add(maskDescription);
        maskPanel.Children.Add(meta);
        Add(header, Group(T("Extraction Mask", "Maske"), maskPanel));
        var inputHeader = new DockPanel();
        chooseFiles = Button(T("Choose Files…", "Dateien auswählen…"), ChooseFiles, "receiptBatchChooseFiles",
            T("Adds PDFs to be processed with the same mask.", "Fügt PDFs hinzu, auf die dieselbe Maske angewendet wird."));
        DockPanel.SetDock(chooseFiles, Dock.Right);
        inputHeader.Children.Add(chooseFiles);
        inputHeader.Children.Add(MainWindow.Text(T("PDF Documents", "PDF-Dokumente"), size: 13, weight: FontWeights.Bold));
        Add(header, inputHeader, 13);

        var footer = new StackPanel();
        KeyboardNavigation.SetTabIndex(footer, 2);
        KeyboardNavigation.SetTabNavigation(footer, KeyboardNavigationMode.Local);
        DockPanel.SetDock(footer, Dock.Bottom);
        panel.Children.Add(footer);
        var location = new StackPanel();
        beside = new RadioButton { Content = T("Beside Each PDF", "Neben dem jeweiligen PDF"),
            GroupName = "receiptDestination", IsChecked = true, MinHeight = 20 };
        custom = new RadioButton { Content = T("Chosen Folder", "Gemeinsamer Zielordner"),
            GroupName = "receiptDestination", MinHeight = 20 };
        beside.SetResourceReference(StyleProperty, "PmtDestination");
        custom.SetResourceReference(StyleProperty, "PmtDestination");
        beside.ToolTip = T("Saves each JSON beside its PDF.", "Speichert jede JSON-Datei neben ihrem PDF.");
        custom.ToolTip = T("Saves all JSON files in one shared folder.", "Speichert alle JSON-Dateien in einem gemeinsamen Ordner.");
        AutomationProperties.SetHelpText(beside, (string)beside.ToolTip);
        AutomationProperties.SetHelpText(custom, (string)custom.ToolTip);
        AutomationProperties.SetAutomationId(beside, "receiptBatchAdjacent");
        AutomationProperties.SetAutomationId(custom, "receiptBatchFolder");
        beside.Checked += (_, _) =>
        {
            if (switchingDestination)
                return;
            outputDirectory = null;
            ResetResults();
        };
        custom.Checked += (_, _) =>
        {
            if (!switchingDestination && outputDirectory == null)
                SelectDestination();
        };
        location.Children.Add(beside);
        location.Children.Add(custom);
        destinationRow = new DockPanel();
        chooseFolder = Button(T("Change Folder…", "Ordner ändern…"), SelectDestination, "receiptBatchChangeDirectory");
        DockPanel.SetDock(chooseFolder, Dock.Right);
        destinationRow.Children.Add(chooseFolder);
        destination = Text("", Appearance.SecondaryKey);
        destination.TextWrapping = TextWrapping.NoWrap;
        destination.TextTrimming = TextTrimming.CharacterEllipsis;
        destination.Margin = new Thickness(0, 0, 6, 0);
        destinationRow.Children.Add(destination);
        Add(location, destinationRow, 4);
        Add(footer, Group(T("JSON Destination", "Ziel für JSON-Dateien"), location, fitWidth: true));
        var actionRow = new DockPanel();
        apply = AsyncButton(T("Apply Mask", "Maske anwenden"), () => RunBatchAsync(), "receiptBatchApply",
            T("Writes one new JSON file per receipt.", "Schreibt eine neue JSON-Datei je Beleg."));
        apply.IsDefault = true;
        exportCsv = AsyncButton(T("Export Combined CSV…", "Gemeinsame CSV exportieren…"), ExportCsvAsync,
            "receiptBatchExportCsv", T("Writes a single CSV for all receipts, including detected invoice rows.",
                "Schreibt eine gemeinsame CSV mit allen Belegen und erkannten Rechnungspositionen."));
        revealCsv = Button(T("Reveal CSV", "CSV anzeigen"), RevealCsv, "receiptBatchRevealCsv",
            T("Shows the exported CSV in File Explorer.", "Zeigt die exportierte CSV im Datei-Explorer."));
        cancel = Button(T("Cancel Batch", "Stapel abbrechen"), Cancel, "receiptBatchCancel");
        var buttons = Wrap(revealCsv, exportCsv, apply, cancel);
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        buttons.MaxWidth = 390;
        DockPanel.SetDock(buttons, Dock.Right);
        actionRow.Children.Add(buttons);
        var progressPanel = new StackPanel();
        progress = new ProgressBar { Height = 5, MaxWidth = 240, HorizontalAlignment = HorizontalAlignment.Left, Width = 220 };
        progress.Visibility = Visibility.Collapsed;
        AutomationProperties.SetName(progress, T("Batch Progress", "Stapelfortschritt"));
        AutomationProperties.SetAutomationId(progress, "receiptBatchProgress");
        progressPanel.Children.Add(progress);
        progressText = Text("", Appearance.SecondaryKey, 11);
        AutomationProperties.SetLiveSetting(progressText, AutomationLiveSetting.Polite);
        AutomationProperties.SetAutomationId(progressText, "receiptBatchStatus");
        Add(progressPanel, progressText, 5);
        actionRow.Children.Add(progressPanel);
        Add(footer, actionRow, 12);

        var dropContent = new DockPanel();
        var hintText = Text(T("Drop PDF documents here", "PDF-Dokumente hier ablegen"), Appearance.SecondaryKey, 11);
        dropHint = Row(DropIcon(12), hintText);
        dropHint.HorizontalAlignment = HorizontalAlignment.Center;
        dropHint.Margin = new Thickness(0, 7, 0, 7);
        DockPanel.SetDock(dropHint, Dock.Bottom);
        dropContent.Children.Add(dropHint);
        var dropCenter = new Grid();
        dropContent.Children.Add(dropCenter);
        list = new ListBox { BorderThickness = new Thickness(0), Background = Brushes.Transparent };
        ScrollViewer.SetHorizontalScrollBarVisibility(list, ScrollBarVisibility.Disabled);
        AutomationProperties.SetAutomationId(list, "receiptBatchFiles");
        AutomationProperties.SetName(list, T("PDF documents", "PDF-Dokumente"));
        dropCenter.Children.Add(list);
        empty = new StackPanel { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center,
            IsHitTestVisible = false };
        empty.Children.Add(DropIcon(18));
        Add(empty, Text(T("Drop PDF documents here", "PDF-Dokumente hier ablegen"), Appearance.SecondaryKey), 8);
        dropCenter.Children.Add(empty);
        dropArea = new Border
        {
            Child = dropContent, CornerRadius = new CornerRadius(6), BorderThickness = new Thickness(1),
            Margin = new Thickness(0, 15, 0, 16), AllowDrop = true, Background = DialogAppearance.DocumentArea,
            BorderBrush = DialogAppearance.Border,
        };
        KeyboardNavigation.SetTabIndex(dropArea, 1);
        KeyboardNavigation.SetTabNavigation(dropArea, KeyboardNavigationMode.Local);
        dropArea.DragOver += (_, e) =>
        {
            bool accepted = active == null && e.Data.GetDataPresent(DataFormats.FileDrop);
            if (accepted)
                dropArea.SetResourceReference(Border.BorderBrushProperty, Appearance.AccentKey);
            else
                dropArea.BorderBrush = DialogAppearance.Border;
            e.Effects = accepted ? DragDropEffects.Copy : DragDropEffects.None;
            e.Handled = true;
        };
        dropArea.DragLeave += (_, _) => dropArea.BorderBrush = DialogAppearance.Border;
        dropArea.Drop += (_, e) =>
        {
            dropArea.BorderBrush = DialogAppearance.Border;
            if (active == null && e.Data.GetDataPresent(DataFormats.FileDrop)
                && e.Data.GetData(DataFormats.FileDrop) is string[] paths)
                AddPaths(paths);
            e.Handled = true;
        };
        panel.Children.Add(dropArea);
        Closing += (_, e) =>
        {
            if (active == null)
                return;
            closing = true;
            e.Cancel = true;
            Cancel();
        };
        Render();
    }

    private void ChooseFiles()
    {
        var picker = new OpenFileDialog
        {
            Filter = "PDF|*.pdf", Multiselect = true, Title = T("Choose PDF Documents", "PDF-Dokumente auswählen"),
        };
        if (picker.ShowDialog(this) == true)
            AddPaths(picker.FileNames);
    }

    private void AddPaths(IEnumerable<string> paths)
    {
        var known = inputs.ToHashSet(StringComparer.OrdinalIgnoreCase);
        var pdfs = paths.Where(path => Path.IsPathFullyQualified(path) && File.Exists(path)
            && Path.GetExtension(path).Equals(".pdf", StringComparison.OrdinalIgnoreCase))
            .Select(CliPath.Native).Where(known.Add).ToArray();
        if (pdfs.Length == 0)
            return;
        inputs.AddRange(pdfs);
        ResetResults();
    }

    private void SelectDestination()
    {
        var picker = new OpenFolderDialog { Title = T("Choose JSON Destination", "JSON-Zielordner auswählen") };
        if (picker.ShowDialog(this) == true)
        {
            outputDirectory = picker.FolderName;
            ResetResults();
        }
        else
            RefreshControls();
    }

    private async Task ChooseMaskAsync()
    {
        var picker = new OpenFileDialog { Filter = "JSON|*.json", Title = T("Choose Extraction Mask", "Extraktionsmaske auswählen") };
        if (picker.ShowDialog(this) != true)
            return;
        var cancellation = new CancellationTokenSource();
        active = cancellation;
        RefreshControls();
        try
        {
            var response = await Client.RequestAsync("loadMask", path: picker.FileName, cancellationToken: cancellation.Token);
            var loaded = ReceiptClient.Decode<ReceiptMask>(response.Field("mask"))
                ?? throw new InvalidDataException(T("The mask could not be read.", "Die Maske konnte nicht gelesen werden."));
            mask = loaded;
            maskPath = picker.FileName;
            ResetResults();
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
        catch (Exception error) when (OperationError(error))
        {
            Status(progressText, error.Message);
        }
        finally
        {
            Finish(cancellation);
        }
    }

    private async Task ExportCsvAsync()
    {
        if (active != null || mask == null || inputs.Count == 0)
            return;
        var picker = new SaveFileDialog
        {
            Filter = "CSV|*.csv", Title = T("Export Combined Receipt CSV", "Gemeinsame Beleg-CSV exportieren"),
            FileName = "receipts.csv", AddExtension = true, DefaultExt = ".csv", OverwritePrompt = false,
        };
        if (picker.ShowDialog(this) == true)
            await RunBatchAsync(picker.FileName);
    }

    private void RevealCsv()
    {
        if (publishedCsv == null)
            return;
        try { Reveal(publishedCsv); }
        catch (Exception error) when (OperationError(error)) { Error(error.Message); }
    }

    private async Task RunBatchAsync(string? csvOutput = null)
    {
        if (active != null || mask == null || inputs.Count == 0)
            return;
        items.Clear();
        publishedCsv = null;
        var cancellation = new CancellationTokenSource();
        active = cancellation;
        string[] sources = [.. inputs];
        progress.Maximum = sources.Length;
        progress.Value = 0;
        progress.Visibility = Visibility.Visible;
        Status(progressText, T($"0 of {sources.Length} documents processed", $"0 von {sources.Length} Dokumenten verarbeitet"));
        Render();
        try
        {
            using var snapshot = new MainWindow.ProfileSnapshot(ReceiptClient.Json(mask));
            var response = await Client.ExtractAsync(snapshot.FileName, sources, outputDirectory, cancellation.Token,
                new Progress<string>(OnProgress), csvOutput);
            if (csvOutput != null && response.Data.String("output") is { } reported)
            {
                string path = CliPath.Native(reported);
                if (Path.IsPathFullyQualified(path) && string.Equals(Path.GetFullPath(path),
                    Path.GetFullPath(csvOutput), StringComparison.OrdinalIgnoreCase))
                    publishedCsv = path;
            }
            var returned = ReceiptClient.Decode<ReceiptBatchResult[]>(response.Data.Field("items")) ?? [];
            var sourceSet = sources.ToHashSet(StringComparer.OrdinalIgnoreCase);
            foreach (var item in returned)
            {
                var source = CliPath.Native(item.Source);
                if (sourceSet.Contains(source))
                    items[source] = item with { Source = source };
            }
            progress.Value = items.Values.Count(item => item.Status != "cancelled");
            Status(progressText, response.Cancelled || response.Data.IsTrue("cancelled")
                ? T("Batch cancelled", "Stapel abgebrochen")
                : response.Data.String("error")
                    ?? T($"{items.Count} of {sources.Length} documents processed", $"{items.Count} von {sources.Length} Dokumenten verarbeitet"));
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            Status(progressText, T("Batch cancelled", "Stapel abgebrochen"));
        }
        catch (Exception error) when (OperationError(error))
        {
            Status(progressText, error.Message);
        }
        finally
        {
            Finish(cancellation);
        }
    }

    private void OnProgress(string line)
    {
        if (active is not { IsCancellationRequested: false })
            return;
        var match = ProgressLine.Match(line);
        if (!match.Success || !int.TryParse(match.Groups[1].Value, out int done)
            || !int.TryParse(match.Groups[2].Value, out int total) || total < 1)
            return;
        progress.Maximum = total;
        progress.Value = Math.Clamp(done, 0, total);
        Status(progressText, T($"{done} of {total} documents processed", $"{done} von {total} Dokumenten verarbeitet"));
    }

    private void Finish(CancellationTokenSource cancellation)
    {
        active = null;
        cancellation.Dispose();
        if (closing)
            Close();
        else
            Render();
    }

    private void Cancel()
    {
        if (active is not { IsCancellationRequested: false } cancellation)
            return;
        cancellation.Cancel();
        Status(progressText, T("Cancelling…", "Wird abgebrochen…"));
        RefreshControls();
    }

    private void ResetResults()
    {
        items.Clear();
        publishedCsv = null;
        progress.Value = 0;
        progress.Visibility = Visibility.Collapsed;
        Status(progressText, "");
        Render();
    }

    private void RefreshControls()
    {
        bool idle = active == null;
        apply.Visibility = idle ? Visibility.Visible : Visibility.Collapsed;
        apply.IsEnabled = idle && mask != null && inputs.Count > 0;
        exportCsv.Visibility = idle ? Visibility.Visible : Visibility.Collapsed;
        exportCsv.IsEnabled = apply.IsEnabled;
        revealCsv.Visibility = idle && publishedCsv != null ? Visibility.Visible : Visibility.Collapsed;
        revealCsv.ToolTip = publishedCsv;
        cancel.Visibility = idle ? Visibility.Collapsed : Visibility.Visible;
        cancel.IsEnabled = active is { IsCancellationRequested: false };
        chooseMask.IsEnabled = chooseFiles.IsEnabled = beside.IsEnabled = custom.IsEnabled = idle;
        chooseFolder.IsEnabled = idle && outputDirectory != null;
        chooseFolder.Visibility = outputDirectory == null ? Visibility.Collapsed : Visibility.Visible;
        switchingDestination = true;
        beside.IsChecked = outputDirectory == null;
        custom.IsChecked = outputDirectory != null;
        switchingDestination = false;
        destination.Text = outputDirectory ?? "";
        destination.ToolTip = outputDirectory;
        destination.MaxWidth = Math.Max(150, ActualWidth - 180);
        destinationRow.Visibility = outputDirectory == null ? Visibility.Collapsed : Visibility.Visible;
        maskTitle.Text = maskPath == null ? T("No mask selected", "Keine Maske ausgewählt") : Path.GetFileName(maskPath);
        maskDescription.Text = mask == null ? "" : $"{mask.Partner} · {mask.DocumentType}";
        maskDescription.Visibility = mask == null ? Visibility.Collapsed : Visibility.Visible;
        empty.Visibility = inputs.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        list.Visibility = inputs.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        dropHint.Visibility = inputs.Count > 0 && idle ? Visibility.Visible : Visibility.Collapsed;
        if (inputs.Count == 0)
            progress.Visibility = Visibility.Collapsed;
    }

    private void Render()
    {
        RefreshControls();
        list.Items.Clear();
        foreach (var path in inputs)
        {
            var labels = new StackPanel();
            labels.Children.Add(MainWindow.Text(Path.GetFileName(path), weight: FontWeights.SemiBold));
            var actionRow = new DockPanel();
            var actions = new List<UIElement>();
            if (items.TryGetValue(path, out var item))
            {
                string status = item.Status switch
                {
                    "success" => T("Extracted", "Extrahiert"), "reviewRequired" => T("Review required", "Prüfung erforderlich"),
                    "cancelled" => T("Cancelled", "Abgebrochen"), _ => T("Failed", "Fehlgeschlagen"),
                };
                var color = item.Status == "success" ? Appearance.SuccessKey
                    : item.Status == "failed" ? Appearance.ErrorKey : Appearance.WarningKey;
                labels.Children.Add(Text(status, color, 11));
                if (item.Diagnostic is { Length: > 0 } diagnostic)
                    labels.Children.Add(Text(diagnostic, Appearance.SecondaryKey, 11));
                if (item.Output is { } output && OutputMatches(path, output))
                    actions.Add(Button(T("Reveal JSON", "JSON anzeigen"), () =>
                    {
                        try { Reveal(output); }
                        catch (Exception error) when (OperationError(error)) { Error(error.Message); }
                    }, "receiptBatchReveal"));
                if (item.Status == "reviewRequired" && mask is { } usedMask)
                    actions.Add(Button(T("Review…", "Prüfen…"),
                        () => new ReceiptEditorWindow(Main, path, usedMask, maskPath, item.Output) { Owner = this }.Show(),
                        "receiptBatchReview"));
            }
            if (active == null)
                actions.Add(Button(T("Remove", "Entfernen"), () =>
                {
                    inputs.Remove(path);
                    ResetResults();
                }, "receiptBatchRemove"));
            var controls = Wrap(actions.ToArray());
            DockPanel.SetDock(controls, Dock.Right);
            controls.Margin = new Thickness(5, 0, 0, 0);
            actionRow.Children.Add(controls);
            actionRow.Children.Add(labels);
            var row = new ListBoxItem { Content = actionRow, HorizontalContentAlignment = HorizontalAlignment.Stretch };
            AutomationProperties.SetName(row, Path.GetFileName(path));
            list.Items.Add(row);
        }
    }

    private bool OutputMatches(string input, string output) => Path.IsPathFullyQualified(output)
        && string.Equals(Path.GetFullPath(output),
            Path.GetFullPath(Path.Combine(outputDirectory ?? Path.GetDirectoryName(input)!, Path.GetFileName(input) + ".json")),
            StringComparison.OrdinalIgnoreCase);

    private static FrameworkElement DropIcon(double size) => new System.Windows.Shapes.Path
    {
        Data = Geometry.Parse("M 3,0 L 9,0 L 14,5 L 14,15 Q 14,17 12,17 L 3,17 Q 1,17 1,15 L 1,2 Q 1,0 3,0 Z M 8,0 L 8,5 L 14,5 M 7.5,8 L 7.5,14 M 5,11.5 L 7.5,14 L 10,11.5"),
        Stroke = DialogAppearance.Secondary, StrokeThickness = 1.3, StrokeLineJoin = PenLineJoin.Round,
        StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round,
        Width = size, Height = size, Stretch = Stretch.Uniform, HorizontalAlignment = HorizontalAlignment.Center,
        IsHitTestVisible = false,
    };
}
