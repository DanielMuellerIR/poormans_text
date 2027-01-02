using System.Globalization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace PoorMansText;

internal sealed partial class ReceiptEditorWindow
{
    private void SetSelection(ReceiptRectangle? rectangle)
    {
        if (!pageReady)
            return;
        selection = rectangle is { IsValid: true } ? rectangle : null;
        RenderSelection();
    }

    private void RenderSelection()
    {
        canvas.SetOverlay(selection, marks.Where(mark => mark.Page == pageIndex).Select(mark => mark.Rectangle));
        selectionPanel.Children.Clear();
        selectionGroup.Visibility = selection == null ? Visibility.Collapsed : Visibility.Visible;
        if (selection is not { } region)
            return;
        var summary = Text(T($"Page {pageIndex + 1} · {Dimensions(region)}", $"Seite {pageIndex + 1} · {Dimensions(region)}"),
            Appearance.SecondaryKey);
        AutomationProperties.SetLiveSetting(summary, AutomationLiveSetting.Polite);
        AutomationProperties.SetAutomationId(summary, "receiptSelectedRegion");
        selectionPanel.Children.Add(summary);
        var add = Button(T("New Region Field", "Neues Feld aus Bereich"), () => ApplyRegion(null), "receiptAddRegionField",
            T("Reads text from the same PDF region on other receipts.", "Liest Text aus demselben PDF-Bereich anderer Belege."));
        add.IsEnabled = mask.Fields.Count < 500;
        var replace = new Button
        {
            Content = T("Replace Field Rule", "Feldzuordnung ersetzen"),
            IsEnabled = mask.Fields.Count > 0,
        };
        DialogAppearance.Compact(replace);
        AutomationProperties.SetAutomationId(replace, "receiptReplaceRegion");
        replace.Click += (_, _) =>
        {
            var menu = new ContextMenu { PlacementTarget = replace, Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
            foreach (var field in mask.Fields)
            {
                var item = new MenuItem { Header = field.Name };
                item.Click += (_, _) => ApplyRegion(field.Id);
                menu.Items.Add(item);
            }
            replace.ContextMenu = menu;
            menu.IsOpen = true;
        };
        Add(selectionPanel, Wrap(add, replace, Button(T("Clear", "Auswahl aufheben"), () => SetSelection(null),
            "receiptClearRegion")));
    }

    private string Dimensions(ReceiptRectangle rectangle) => string.Format(CultureInfo.GetCultureInfo(T("en", "de")),
        "x {0:0.0}, y {1:0.0} · {2:0.0} × {3:0.0} mm", rectangle.X, rectangle.Y, rectangle.Width, rectangle.Height);

    private void ShowCoordinates()
    {
        if (!pageReady || pageIndex >= pages.Length)
            return;
        var bounds = pages[pageIndex].Bounds;
        var initial = selection ?? new ReceiptRectangle(bounds.X, bounds.Y,
            Math.Min(bounds.Width, 30), Math.Min(bounds.Height, 12));
        var culture = CultureInfo.GetCultureInfo(T("en", "de"));
        string Value(double number) => number.ToString("0.###", culture);
        var panel = new StackPanel { Margin = new Thickness(20) };
        var dialog = Sheet(T("Select a PDF Region", "PDF-Bereich auswählen"), 455, 345, panel);
        Add(panel, Text(T("Enter millimeters from the unrotated PDF origin at bottom left.",
            "Gib Millimeter ab der linken unteren Ecke des ungedrehten PDF-Koordinatensystems ein."),
            Appearance.SecondaryKey));
        Add(panel, Text(Dimensions(bounds), Appearance.MutedKey, 11), 4);
        var x = Entry(Value(initial.X), "x", "regionX");
        var y = Entry(Value(initial.Y), "y", "regionY");
        var width = Entry(Value(initial.Width), T("Width", "Breite"), "regionWidth");
        var height = Entry(Value(initial.Height), T("Height", "Höhe"), "regionHeight");
        Add(panel, Labeled("x (mm)", x));
        Add(panel, Labeled("y (mm)", y));
        Add(panel, Labeled(T("Width (mm)", "Breite (mm)"), width));
        Add(panel, Labeled(T("Height (mm)", "Höhe (mm)"), height));

        bool Read(TextBox input, out double result) =>
            double.TryParse(input.Text, NumberStyles.Float, culture, out result)
            || double.TryParse(input.Text, NumberStyles.Float, CultureInfo.InvariantCulture, out result);
        ReceiptRectangle? Rectangle()
        {
            if (!Read(x, out var left) || !Read(y, out var bottom) || !Read(width, out var w) || !Read(height, out var h))
                return null;
            var rectangle = new ReceiptRectangle(left, bottom, w, h);
            const double tolerance = 0.001;
            if (!rectangle.IsValid || left < bounds.X - tolerance || bottom < bounds.Y - tolerance
                || left + w > bounds.X + bounds.Width + tolerance || bottom + h > bounds.Y + bounds.Height + tolerance)
                return null;
            return rectangle;
        }
        var accept = Button(T("Select Region", "Bereich auswählen"), () => dialog.DialogResult = true);
        accept.IsDefault = true;
        accept.IsEnabled = Rectangle() != null;
        foreach (var control in new[] { x, y, width, height })
            control.TextChanged += (_, _) => accept.IsEnabled = Rectangle() != null;
        var cancel = Button(T("Cancel", "Abbrechen"), () => dialog.DialogResult = false);
        cancel.IsCancel = true;
        Add(panel, Wrap(accept, cancel), 10);
        dialog.Loaded += (_, _) => { x.Focus(); x.SelectAll(); };
        if (dialog.ShowDialog() == true && Rectangle() is { } selected)
        {
            SetSelection(selected);
            canvas.Reveal(selected);
        }
    }

    private void ApplyRegion(string? existingField)
    {
        if (selection is not { } selected || !pageReady)
            return;
        var rule = new ReceiptRule(Region: new ReceiptRegion(pageIndex, selected));
        if (existingField == null)
        {
            if (mask.Fields.Count >= 500)
                return;
            var names = mask.Fields.Select(field => field.Name).ToHashSet(StringComparer.Ordinal);
            var name = Enumerable.Range(1, names.Count + 1).Select(index => T($"Field {index}", $"Feld {index}"))
                .First(title => !names.Contains(title));
            mask.Fields.Add(new ReceiptField(Guid.NewGuid().ToString("D").ToUpperInvariant(), name, rule));
        }
        else
        {
            int index = mask.Fields.FindIndex(field => field.Id == existingField);
            if (index < 0)
                return;
            mask.Fields[index] = mask.Fields[index] with { Rule = rule };
            RemoveFieldCorrections(existingField);
        }
        marks = [];
        SetSelection(null);
        RenderFields();
        RenderSuggestions();
        Changed();
    }

    private void RenderSuggestions()
    {
        suggestionsPanel.Children.Clear();
        var names = mask.Fields.Select(field => field.Name).ToHashSet(StringComparer.Ordinal);
        var rules = mask.Fields.Select(field => field.Rule).Concat(rejected).ToHashSet();
        var visible = suggestions.Where(field => !names.Contains(field.Name) && !rules.Contains(field.Rule)).ToArray();
        suggestionsGroup.Visibility = visible.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        foreach (var field in visible)
        {
            var item = new DockPanel();
            var accept = Button(T("Accept", "Übernehmen"), () => AcceptSuggestions([field]), "receiptAcceptSuggestion");
            accept.IsEnabled = mask.Fields.Count < 500;
            var dismiss = Button(T("Reject", "Verwerfen"), () => RejectSuggestions([field]), "receiptRejectSuggestion");
            AutomationProperties.SetName(accept, T($"Accept {field.Name}", $"{field.Name} übernehmen"));
            AutomationProperties.SetName(dismiss, T($"Reject {field.Name}", $"{field.Name} verwerfen"));
            var buttons = Row(accept, dismiss);
            DockPanel.SetDock(buttons, Dock.Right);
            buttons.Margin = new Thickness(6, 0, 0, 0);
            item.Children.Add(buttons);
            var description = new StackPanel();
            description.Children.Add(Text(field.Name));
            var value = suggestedValues.FirstOrDefault(candidate => candidate.Id.Equals(field.Id, StringComparison.OrdinalIgnoreCase));
            if (value is { Value: { } extracted, Sources.Length: > 0 })
            {
                var show = AsyncButton(extracted, () => ShowEvidenceAsync(value.Sources), "receiptSuggestionSource");
                show.HorizontalAlignment = HorizontalAlignment.Left;
                description.Children.Add(show);
            }
            else if (value != null)
                description.Children.Add(Text(TranslateStatus(value.Status), Appearance.SecondaryKey, 11));
            item.Children.Add(description);
            Add(suggestionsPanel, item);
        }
        if (visible.Length > 0)
        {
            Add(suggestionsPanel, new Separator(), 5);
            var acceptAll = Button(T("Accept All", "Alle übernehmen"), () => AcceptSuggestions(visible), "receiptAcceptAll");
            acceptAll.IsEnabled = mask.Fields.Count < 500;
            Add(suggestionsPanel, Wrap(Button(T("Reject All", "Alle verwerfen"), () => RejectSuggestions(visible),
                "receiptRejectAll"), acceptAll), 4);
        }
    }

    private void AcceptSuggestions(IEnumerable<ReceiptField> chosen)
    {
        var existingNames = mask.Fields.Select(field => field.Name).ToHashSet(StringComparer.Ordinal);
        var known = mask.Fields.Select(field => field.Rule).Concat(rejected).ToHashSet();
        foreach (var field in chosen)
        {
            if (mask.Fields.Count >= 500)
                break;
            if (!existingNames.Contains(field.Name) && !known.Contains(field.Rule))
            {
                existingNames.Add(field.Name);
                known.Add(field.Rule);
                mask.Fields.Add(field);
            }
        }
        RenderFields();
        RenderSuggestions();
        Changed();
    }

    private void RejectSuggestions(IEnumerable<ReceiptField> chosen)
    {
        rejected.UnionWith(chosen.Select(field => field.Rule));
        RenderSuggestions();
    }

    private void RenderFields()
    {
        valuesPanels.Clear();
        fieldsPanel.Children.Clear();
        if (mask.Fields.Count == 0)
        {
            Add(fieldsPanel, Text(T("Accept a suggestion or select a PDF region to add a field.",
                "Übernimm einen Vorschlag oder markiere einen PDF-Bereich für ein neues Feld."), Appearance.SecondaryKey));
            return;
        }
        foreach (var field in mask.Fields)
        {
            if (reviewOnly && values.TryGetValue(field.Id, out var current)
                && current.Status is not ("ambiguous" or "missing"))
                continue;
            if (fieldsPanel.Children.Count > 0)
                Add(fieldsPanel, new Separator(), 8);
            var group = new StackPanel();
            var nameRow = new DockPanel();
            var remove = Button(T("Remove", "Entfernen"), () =>
            {
                mask.Fields.RemoveAll(item => item.Id == field.Id);
                RemoveFieldCorrections(field.Id);
                marks = [];
                RenderSelection();
                RenderFields();
                RenderSuggestions();
                Changed();
            }, "receiptRemoveField");
            remove.Margin = new Thickness(6, 0, 0, 0);
            AutomationProperties.SetName(remove, T($"Remove {field.Name}", $"{field.Name} entfernen"));
            DockPanel.SetDock(remove, Dock.Right);
            nameRow.Children.Add(remove);
            var name = Entry(field.Name, T("Field Name", "Feldname"), $"receiptField-{field.Id}");
            name.TextChanged += (_, _) =>
            {
                int index = mask.Fields.FindIndex(item => item.Id == field.Id);
                if (index < 0)
                    return;
                mask.Fields[index] = mask.Fields[index] with { Name = name.Text };
                RenderSuggestions();
                Changed();
            };
            nameRow.Children.Add(name);
            group.Children.Add(nameRow);

            string rule = field.Rule.Region is { } region
                ? T($"Region on page {region.Page + 1} · {Dimensions(region.Rectangle)}",
                    $"Bereich auf Seite {region.Page + 1} · {Dimensions(region.Rectangle)}")
                : field.Rule.RightOf is { } label
                    ? T($"Right of “{label.Label}” · {TranslateKind(label.Kind)}",
                        $"Rechts neben „{label.Label}“ · {TranslateKind(label.Kind)}") : "";
            Add(group, Text(rule, Appearance.SecondaryKey, 11), 3);
            var value = new StackPanel();
            Add(group, value, 4);
            valuesPanels.Add(field.Id, value);
            Add(fieldsPanel, group, 6);
        }
        if (reviewOnly && fieldsPanel.Children.Count == 0)
            Add(fieldsPanel, Text(T("All fields have been reviewed.", "Alle Felder sind geprüft."), Appearance.SecondaryKey));
        RenderValues();
    }

    private void RenderValues()
    {
        foreach (var field in mask.Fields)
        {
            if (!valuesPanels.TryGetValue(field.Id, out var panel))
                continue;
            panel.Children.Clear();
            if (!values.TryGetValue(field.Id, out var value))
                continue;

            var extracted = new TextBox
            {
                Text = value.Value ?? "—", IsReadOnly = true, TextWrapping = TextWrapping.Wrap, BorderThickness = new Thickness(0),
                MaxHeight = 100, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Background = System.Windows.Media.Brushes.Transparent,
            };
            AutomationProperties.SetName(extracted, T($"Extracted value for {field.Name}", $"Extrahierter Wert für {field.Name}"));
            panel.Children.Add(extracted);
            string color = value.Status is "ambiguous" or "missing" ? Appearance.WarningKey : Appearance.SecondaryKey;
            var row = Wrap(Text(TranslateStatus(value.Status), color, 11));
            if (value.Sources.Length > 0)
            {
                var evidence = value.SelectedSource is int selected && selected >= 0 && selected < value.Sources.Length
                    ? [value.Sources[selected]] : value.Sources;
                row.Children.Add(AsyncButton(T("Show Source", "Fundstelle zeigen"),
                    () => ShowEvidenceAsync(evidence), "receiptShowSource"));
                if (value.Status == "ambiguous" && value.Value == null)
                    Add(panel, CandidateChoices(field, value), 7);
            }
            row.Children.Add(Button(T("Correct Value…", "Wert korrigieren…"), () => Correct(field, value), "receiptCorrectValue",
                T("Applies to this receipt. The extraction rule stays the same.",
                    "Gilt für diesen Beleg. Die Extraktionsregel bleibt unverändert.")));
            Add(panel, row, 3);
            if (value.Diagnostic is { Length: > 0 } diagnostic)
                Add(panel, Text(diagnostic, color, 11), 3);
        }
    }

    private FrameworkElement CandidateChoices(ReceiptField field, ReceiptValue value)
    {
        var choices = new StackPanel();
        var labels = value.Sources.Select(source => T($"Page {source.Page + 1} · {source.Text}",
            $"Seite {source.Page + 1} · {source.Text}")).ToArray();
        var picker = new ComboBox { ItemsSource = labels, SelectedIndex = 0 };
        AutomationProperties.SetName(picker, T($"Candidates for {field.Name}", $"Kandidaten für {field.Name}"));
        AutomationProperties.SetAutomationId(picker, "receiptCandidates");
        var identity = Identity;
        var document = SourcePath;
        int capturedRevision = revision;
        var show = AsyncButton(T("Show Candidate", "Kandidat zeigen"), () => picker.SelectedIndex < 0
            ? Task.CompletedTask : ShowEvidenceAsync([value.Sources[picker.SelectedIndex]]), "receiptShowCandidate");
        var use = Button(T("Use Candidate", "Kandidat übernehmen"), () =>
        {
            if (picker.SelectedIndex < 0 || identity == null || Identity != identity || SourcePath != document
                || revision != capturedRevision)
                return;
            if (!candidateSelections.TryGetValue(document, out var selections))
            {
                selections = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
                candidateSelections.Add(document, selections);
            }
            selections[field.Id] = picker.SelectedIndex;
            if (corrections.TryGetValue(document, out var edits))
                edits.Remove(field.Id);
            Changed();
        }, "receiptUseCandidate", T("Chooses this detected value for the current receipt.",
            "Übernimmt diesen gefundenen Wert für den aktuellen Beleg."));
        Add(choices, picker);
        Add(choices, Wrap(show, use), 4);
        return choices;
    }

    private async Task ShowEvidenceAsync(ReceiptEvidence[] evidence)
    {
        if (evidence.Length == 0 || !pageReady)
            return;
        marks = evidence.Where(item => item.Page >= 0 && item.Page < pages.Length && item.Rectangle.IsValid).ToArray();
        if (marks.FirstOrDefault() is not { } first)
            return;
        if (first.Page != pageIndex)
            await VisitPageAsync(first.Page);
        else
        {
            RenderSelection();
            canvas.Reveal(first.Rectangle);
        }
    }

    private void Correct(ReceiptField field, ReceiptValue value)
    {
        if (Identity is not { } identity)
            return;
        string source = SourcePath;
        var panel = new StackPanel { Margin = new Thickness(20) };
        var dialog = Sheet(T("Correct Current Value", "Aktuellen Wert korrigieren"), 475, 280, panel);
        Add(panel, MainWindow.Text(field.Name, size: 15, weight: FontWeights.SemiBold));
        Add(panel, Text(T("This correction applies only to the current result.",
            "Diese Korrektur gilt nur für das aktuelle Ergebnis."), Appearance.SecondaryKey));
        var input = Entry(value.Value ?? "", T("Value", "Wert"), "receiptCorrection");
        Add(panel, Labeled(T("Value", "Wert"), input));
        var accept = Button(T("Apply Correction", "Korrektur übernehmen"), () => dialog.DialogResult = true,
            "receiptApplyCorrection");
        accept.IsEnabled = !string.IsNullOrWhiteSpace(input.Text);
        accept.IsDefault = true;
        input.TextChanged += (_, _) => accept.IsEnabled = !string.IsNullOrWhiteSpace(input.Text);
        var cancel = Button(T("Cancel", "Abbrechen"), () => dialog.DialogResult = false);
        cancel.IsCancel = true;
        Add(panel, Wrap(accept, cancel), 12);
        dialog.Loaded += (_, _) => { input.Focus(); input.SelectAll(); };
        if (dialog.ShowDialog() != true || SourcePath != source || Identity != identity)
            return;
        if (!corrections.TryGetValue(source, out var edits))
        {
            edits = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            corrections.Add(source, edits);
        }
        edits[field.Id] = input.Text;
        if (candidateSelections.TryGetValue(source, out var selections))
            selections.Remove(field.Id);
        Changed();
    }

    private void RemoveFieldCorrections(string id)
    {
        foreach (var edits in corrections.Values)
            edits.Remove(id);
        foreach (var selections in candidateSelections.Values)
            selections.Remove(id);
    }

    private string TranslateKind(string kind) => kind switch
    {
        "date" => T("Date", "Datum"),
        "identifier" => T("Identifier", "Kennung"),
        _ => kind,
    };

    private string TranslateStatus(string status) => status switch
    {
        "confirmed" => T("Confirmed", "Bestätigt"),
        "corrected" => T("Corrected", "Korrigiert"),
        "missing" => T("Missing", "Fehlt"),
        "ambiguous" => T("Ambiguous", "Mehrdeutig"),
        _ => status,
    };
}
