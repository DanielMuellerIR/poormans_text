using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using Microsoft.Win32;

namespace PoorMansText;

internal sealed partial class ReceiptEditorWindow
{
    private const int MaximumComparisonInputs = 50;

    private async Task SuggestMaskAsync()
    {
        if (active != null || !pageReady || Identity is not { } identity)
            return;
        var picker = new OpenFileDialog
        {
            Filter = "JSON|*.json", Multiselect = true,
            Title = T("Choose Saved Masks", "Gespeicherte Masken auswählen"),
        };
        if (picker.ShowDialog(this) != true)
            return;
        if (picker.FileNames.Length > MaximumComparisonInputs)
        {
            Status(jobStatus, T("Select at most 50 saved masks.", "Wähle höchstens 50 gespeicherte Masken aus."));
            return;
        }

        string source = SourcePath;
        int capturedRevision = revision;
        ReceiptMaskSuggestion? suggestion = null;
        Status(maskSuggestionStatus, "");
        debounce.Stop();
        await RunAsync(T("Comparing saved masks…", "Gespeicherte Masken werden verglichen…"), async cancellation =>
        {
            var response = await Client.RequestAsync("suggestMask", source, sourceIdentity: identity,
                cancellationToken: cancellation, maskPaths: picker.FileNames);
            suggestion = ReceiptClient.Decode<ReceiptMaskSuggestion>(response.Field("maskSuggestion"));
            Status(jobStatus, "");
            if (suggestion == null)
                Status(maskSuggestionStatus, T("No unique matching mask found.", "Keine eindeutig passende Maske gefunden."));
        });
        if (suggestion is { } proposed && !closing && active == null
            && SourcePath == source && Identity == identity && revision == capturedRevision)
        {
            string path = CliPath.Native(proposed.Path);
            string prompt = T(
                $"Use “{Path.GetFileName(path)}” for {proposed.Mask.Partner} · {proposed.Mask.DocumentType}?\n"
                    + $"{proposed.MatchedCount} of {proposed.FieldCount} fields matched.",
                $"„{Path.GetFileName(path)}“ für {proposed.Mask.Partner} · {proposed.Mask.DocumentType} verwenden?\n"
                    + $"{proposed.MatchedCount} von {proposed.FieldCount} Feldern gefunden.");
            if (MessageBox.Show(this, prompt, T("Suggested Mask", "Vorgeschlagene Maske"),
                MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) == MessageBoxResult.Yes)
            {
                if (SameMask(proposed.Mask, mask))
                {
                    maskPath = path;
                    UpdateControls();
                }
                else
                    ApplyLoadedMask(proposed.Mask, path);
            }
        }
        ResumePendingEvaluation();
    }

    private async Task CompareDocumentsAsync()
    {
        if (active != null || documents.Count < 2 || mask.Fields.Count == 0)
            return;
        string[] sources = [.. documents];
        var snapshot = MaskSnapshot();
        ReceiptBatchEvaluation? comparison = null;
        debounce.Stop();
        await RunAsync(T("Comparing test PDFs…", "Prüf-PDFs werden verglichen…"), async cancellation =>
        {
            var response = await Client.RequestAsync("evaluateBatch", mask: snapshot, cancellationToken: cancellation,
                sources: sources);
            comparison = ReceiptClient.Decode<ReceiptBatchEvaluation>(response.Field("batchEvaluation"))
                ?? throw new InvalidDataException(T("The receipt comparison is missing.", "Der Belegvergleich fehlt."));
            Status(jobStatus, "");
        });
        if (comparison != null && active == null && !closing)
        {
            if (SameMask(snapshot, mask) && sources.SequenceEqual(documents, StringComparer.OrdinalIgnoreCase))
                ShowComparison(comparison);
            else
                Status(jobStatus, T("The mask or test PDFs changed. Compare again.",
                    "Die Maske oder die Prüf-PDFs haben sich geändert. Starte den Vergleich erneut."));
        }
        ResumePendingEvaluation();
    }

    private void ResumePendingEvaluation()
    {
        // Ein Hilfsauftrag soll eine bereits vorgemerkte Auswertung nicht verdrängen.
        if (!closing && active == null && pageReady && mask.Fields.Count > 0
            && result.ValueKind != System.Text.Json.JsonValueKind.Object)
            debounce.Start();
    }

    private void ShowComparison(ReceiptBatchEvaluation comparison)
    {
        var content = new DockPanel { Margin = new Thickness(18) };
        var dialog = Sheet(T("Test PDF Results", "Ergebnisse der Prüf-PDFs"), 760, 525, content);
        AutomationProperties.SetAutomationId(dialog, "receiptComparison");
        var footer = new DockPanel { Margin = new Thickness(0, 12, 0, 0) };
        var done = Button(T("Done", "Fertig"), () => dialog.Close());
        done.IsCancel = true;
        DockPanel.SetDock(done, Dock.Right);
        footer.Children.Add(done);
        footer.Children.Add(Text(T("Counts show mask matches before manual corrections.",
            "Die Zählung zeigt Maskentreffer vor manuellen Korrekturen."), Appearance.SecondaryKey, 11));
        DockPanel.SetDock(footer, Dock.Bottom);
        content.Children.Add(footer);

        var tables = new Grid();
        tables.RowDefinitions.Add(new RowDefinition());
        tables.RowDefinitions.Add(new RowDefinition());
        var documentTable = ReceiptTable("receiptComparisonDocuments", T("PDF Documents", "PDF-Dokumente"),
            (T("PDF", "PDF"), "DisplaySource", 205),
            (T("Confirmed", "Eindeutig"), nameof(ReceiptDocumentCoverage.Confirmed), 76),
            (T("Missing", "Fehlt"), nameof(ReceiptDocumentCoverage.Missing), 58),
            (T("Ambiguous", "Mehrdeutig"), nameof(ReceiptDocumentCoverage.Ambiguous), 82),
            (T("Diagnostic", "Hinweis"), nameof(ReceiptDocumentCoverage.Diagnostic), 250));
        var duplicateNames = comparison.Documents.GroupBy(
                document => Path.GetFileName(CliPath.Native(document.Source)), StringComparer.OrdinalIgnoreCase)
            .Where(group => group.Count() > 1).Select(group => group.Key).ToHashSet(StringComparer.OrdinalIgnoreCase);
        documentTable.ItemsSource = comparison.Documents.Select(document =>
        {
            var path = CliPath.Native(document.Source);
            var name = Path.GetFileName(path);
            return new
            {
                Source = path,
                DisplaySource = duplicateNames.Contains(name) ? path : name,
                document.Confirmed,
                document.Missing,
                document.Ambiguous,
                Diagnostic = document.Status == "failed"
                    ? T($"Failed: {document.Diagnostic}", $"Fehlgeschlagen: {document.Diagnostic}") : document.Diagnostic,
            };
        });
        documentTable.ItemContainerStyle = new Style(typeof(ListViewItem))
        {
            Setters =
            {
                new Setter(AutomationProperties.NameProperty, new Binding("Source")),
                new Setter(FrameworkElement.ToolTipProperty, new Binding("Source")),
            },
        };
        var fieldTable = ReceiptTable("receiptComparisonFields", T("Fields Across Test PDFs", "Feldtreffer in den Prüf-PDFs"),
            (T("Field", "Feld"), nameof(ReceiptFieldCoverage.Field), 205),
            (T("Confirmed", "Eindeutig"), nameof(ReceiptFieldCoverage.Confirmed), 76),
            (T("Missing", "Fehlt"), nameof(ReceiptFieldCoverage.Missing), 58),
            (T("Ambiguous", "Mehrdeutig"), nameof(ReceiptFieldCoverage.Ambiguous), 82));
        fieldTable.ItemsSource = comparison.Fields;
        var documentsGroup = ComparisonGroup(T("PDF Documents", "PDF-Dokumente"), documentTable);
        var fieldsGroup = ComparisonGroup(T("Fields Across Test PDFs", "Feldtreffer in den Prüf-PDFs"), fieldTable);
        fieldsGroup.Margin = new Thickness(0, 6, 0, 0);
        Grid.SetRow(fieldsGroup, 1);
        tables.Children.Add(documentsGroup);
        tables.Children.Add(fieldsGroup);
        content.Children.Add(tables);
        dialog.ShowDialog();
    }

    private static FrameworkElement ComparisonGroup(string title, ListView table)
    {
        var group = new DockPanel();
        var heading = MainWindow.Text(title, size: 12, weight: FontWeights.Medium);
        heading.Margin = new Thickness(0, 0, 0, 4);
        AutomationProperties.SetHeadingLevel(heading, AutomationHeadingLevel.Level2);
        DockPanel.SetDock(heading, Dock.Top);
        group.Children.Add(heading);
        group.Children.Add(table);
        return group;
    }

    private void RenderInvoice()
    {
        invoicePanel.Children.Clear();
        if (ReceiptClient.Decode<ReceiptTotals>(result.Field("totals")) is { } totals)
        {
            var amounts = new StackPanel();
            Add(amounts, TotalRow(T("Net", "Netto"), totals.Net, totals.Candidates?.Net));
            Add(amounts, TotalRow(T("Tax", "Steuer"), totals.Tax, totals.Candidates?.Tax), 3);
            Add(amounts, TotalRow(T("Gross", "Brutto"), totals.Gross, totals.Candidates?.Gross), 3);
            var (message, color) = totals.Status switch
            {
                "matched" => (T("Net plus tax equals gross.", "Netto plus Steuer ergibt brutto."), Appearance.SuccessKey),
                "mismatch" => (T("Net plus tax differs from gross.", "Netto plus Steuer weicht von brutto ab."), Appearance.WarningKey),
                "ambiguous" => (T("The printed totals are ambiguous.", "Die gedruckten Summen sind mehrdeutig."), Appearance.WarningKey),
                _ => (T("The printed totals could not all be identified.", "Die gedruckten Summen wurden nur teilweise erkannt."),
                    Appearance.SecondaryKey),
            };
            var status = Text(message, color, 11);
            AutomationProperties.SetAutomationId(status, "receiptTotalsStatus");
            Add(amounts, status, 7);
            Add(invoicePanel, Group(T("Invoice Totals", "Rechnungssummen"), amounts));
        }

        var items = ReceiptClient.Decode<ReceiptLineItem[]>(result.Field("lineItems")) ?? [];
        bool incomplete = result.IsTrue("lineItemsMayBeIncomplete");
        if (items.Length > 0 || incomplete)
        {
            var positions = new StackPanel();
            if (incomplete)
                Add(positions, Text(T("The invoice table may be incomplete.",
                    "Die erkannte Rechnungstabelle kann unvollständig sein."), Appearance.WarningKey, 11));
            if (items.Length > 0)
            {
                var table = ReceiptTable("receiptInvoicePositions", T("Invoice Line Items", "Rechnungspositionen"),
                    (T("No.", "Pos."), nameof(ReceiptLineItem.Position), 38),
                    (T("Description", "Beschreibung"), nameof(ReceiptLineItem.Description), 126),
                    (T("Qty.", "Menge"), nameof(ReceiptLineItem.Quantity), 51),
                    (T("Price", "Preis"), nameof(ReceiptLineItem.UnitPrice), 64),
                    (T("Amount", "Betrag"), nameof(ReceiptLineItem.Amount), 65));
                table.MaxHeight = 215;
                table.ItemsSource = items;
                var source = AsyncButton(T("Show Source", "Fundstelle zeigen"), async () =>
                {
                    if (table.SelectedItem is ReceiptLineItem item)
                        await ShowEvidenceAsync(item.Sources);
                }, "receiptLineItemSource", T("Highlights the selected invoice row on its PDF page.",
                    "Markiert die ausgewählte Rechnungsposition auf der PDF-Seite."));
                source.HorizontalAlignment = HorizontalAlignment.Left;
                source.IsEnabled = false;
                table.SelectionChanged += (_, _) => source.IsEnabled = table.SelectedItem is ReceiptLineItem;
                Add(positions, table, 6);
                Add(positions, source, 6);
            }
            Add(invoicePanel, Group(T("Invoice Line Items", "Rechnungspositionen"), positions), 16);
        }
        invoicePanel.Visibility = invoicePanel.Children.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private FrameworkElement TotalRow(string title, ReceiptEvidence? evidence, ReceiptEvidence[]? candidates)
    {
        var sources = evidence != null ? new[] { evidence } : candidates ?? [];
        var row = new StackPanel();
        Add(row, Text(title, Appearance.SecondaryKey, 11));
        if (sources.Length == 0)
            Add(row, Text("—", Appearance.SecondaryKey), 2);
        else
        {
            var controls = sources.Select(source =>
            {
                var control = AsyncButton(source.Text, () => ShowEvidenceAsync([source]),
                    help: T("Highlights this amount on its PDF page.", "Markiert diesen Betrag auf der PDF-Seite."));
                AutomationProperties.SetName(control, $"{title}: {source.Text}");
                return (UIElement)control;
            });
            Add(row, Wrap(controls.ToArray()), 2);
        }
        return row;
    }

    private static ListView ReceiptTable(string id, string label,
        params (string Header, string Property, double Width)[] columns)
    {
        var grid = new GridView();
        foreach (var column in columns)
            grid.Columns.Add(new GridViewColumn
            {
                Header = column.Header, Width = column.Width, DisplayMemberBinding = new Binding(column.Property),
            });
        var table = new ListView { View = grid, Background = DialogAppearance.Field, BorderBrush = DialogAppearance.Border };
        table.SetResourceReference(ForegroundProperty, "PmtText");
        AutomationProperties.SetAutomationId(table, id);
        AutomationProperties.SetName(table, label);
        return table;
    }
}
