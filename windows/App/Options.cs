using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Microsoft.Win32;

namespace PoorMansText;

public sealed partial class MainWindow
{
    private StackPanel BuildOptions()
    {
        var panel = new StackPanel { Margin = new Thickness(0, 8, 0, 0) };
        var location = new DockPanel { HorizontalAlignment = HorizontalAlignment.Left };
        var choose = ActionButton(T("Choose…", "Auswählen…"), ChooseDestination,
            "chooseDestination", T("Selects the parent folder for new results.", "Wählt den übergeordneten Ordner für neue Ergebnisse."));
        var reset = ActionButton(T("Reset", "Zurücksetzen"), () =>
        {
            Options.Destination = null;
            OptionsChanged();
            options.Content = BuildOptions();
        }, "resetDestination");
        DialogAppearance.Compact(choose);
        DialogAppearance.Compact(reset);
        choose.FontSize = reset.FontSize = CompactFontSize;
        if (Options.Destination != null)
        {
            reset.Margin = new Thickness(5, 0, 0, 0);
            DockPanel.SetDock(reset, Dock.Right);
            location.Children.Add(reset);
        }
        DockPanel.SetDock(choose, Dock.Right);
        location.Children.Add(choose);
        var destination = Text(Options.Destination ?? selectedProfile?.OutputDirectory
            ?? T("Next to each source", "Neben jeder Quelldatei"), size: CompactFontSize);
        destination.TextWrapping = TextWrapping.NoWrap;
        destination.TextTrimming = TextTrimming.CharacterEllipsis;
        destination.ToolTip = destination.Text;
        destination.Margin = new Thickness(0, 0, 6, 0);
        location.Children.Add(destination);
        panel.Children.Add(Labeled(T("Destination", "Zielordner"), location));

        AddSpaced(panel, Labeled(T("Tables", "Tabellen"), Choice("spreadsheetFormat", Options.Spreadsheet,
            value => { Options.Spreadsheet = value; OptionsChanged(); },
            T("Markdown creates a readable table. Tab-separated text separates cells with tabs for use in spreadsheet tools.",
                "Markdown erzeugt eine lesbare Tabelle. Tabgetrennter Text eignet sich für Tabellenprogramme."),
            ("table", T("Markdown tables", "Markdown-Tabellen")), ("tsv", T("Tab-separated text", "Tabgetrennter Text")))), 7);
        AddSpaced(panel, Labeled(T("DOCX text changes", "DOCX-Textänderungen"), Choice("docxChangeMode", Options.DocxChanges,
            value => { Options.DocxChanges = value; OptionsChanged(); },
            T("Controls tracked text changes in DOCX. Comments retain their authors and source references.",
                "Steuert nachverfolgte DOCX-Textänderungen. Kommentare behalten Urheber und Quellverweis."),
            ("accept", T("Accept changes", "Änderungen annehmen")), ("reject", T("Reject changes", "Änderungen ablehnen")),
            ("mark", T("Mark changes visibly", "Änderungen sichtbar markieren")))), 7);
        AddSpaced(panel, Labeled(T("Images", "Bilder"), Choice("imageOcr", Options.ImageOcr,
            value => { Options.ImageOcr = value; OptionsChanged(); },
            T("Add text recognized locally, or keep just the image.", "Lokal erkannten Text hinzufügen oder nur das Bild behalten."),
            ("on", T("Add local OCR text", "Lokal erkannten Text ergänzen")),
            ("off", T("Keep only the image", "Nur das Bild behalten")))), 7);
        AddSpaced(panel, Labeled(T("PDF OCR", "PDF-Texterkennung"), Choice("pdfOcr", Options.PdfOcr,
            value => { Options.PdfOcr = value; OptionsChanged(); },
            T("Automatic recognizes pages without usable embedded text. Always checks all pages.",
                "Automatisch erkennt Seiten ohne brauchbare Textebene. Immer prüft alle Seiten."),
            ("auto", T("Automatic", "Automatisch")), ("always", T("Always", "Immer")), ("off", T("Off", "Aus")))), 7);
        AddSpaced(panel, Labeled(T("OCR method", "OCR-Methode"), Choice("ocrMethod", Options.OcrMethod,
            value => { Options.OcrMethod = value; OptionsChanged(); },
            T("Structured OCR uses a verified local model when installed and may fall back to standard OCR.",
                "Strukturierte OCR nutzt ein installiertes, geprüftes lokales Modell und kann auf Standard-OCR zurückfallen."),
            ("standard", T("Standard OCR", "Standard-OCR")), ("structured", T("Structured OCR", "Strukturierte OCR")))), 7);
        var languages = Entry(Options.OcrLanguages, "ocrLanguages", T(
            "Separate language codes with commas, such as de,en. Leave empty for automatic selection.",
            "Sprachcodes mit Kommas trennen, etwa de,en. Leer lassen für die automatische Auswahl."));
        languages.TextChanged += (_, _) => { Options.OcrLanguages = languages.Text; OptionsChanged(); };
        AutomationProperties.SetName(languages, T("OCR languages", "OCR-Sprachen"));
        var languageField = PreviewAppearance.Entry(languages, T("OCR languages (empty: automatic; e.g. de,en)",
            "OCR-Sprachen (leer: automatisch; z. B. de,en)"), compact: true);
        languages.MinHeight = languages.Height = 21;
        AddSpaced(panel, languageField, 8);
        AddSpaced(panel, Labeled(T("PDF text order", "PDF-Textreihenfolge"), Choice("pdfTextOrder", Options.PdfLayout,
            value => { Options.PdfLayout = value; OptionsChanged(); },
            T("Automatic tries to identify columns and reading order.", "Automatisch erkennt nach Möglichkeit Spalten und Lesereihenfolge."),
            ("auto", T("Automatic layout", "Automatisches Layout")),
            ("legacy", T("Legacy extraction", "Bisherige Textextraktion")))), 7);
        AddSpaced(panel, OptionToggle(T("Remove repeated PDF headers and footers", "Wiederkehrende PDF-Kopf- und Fußzeilen entfernen"),
            "pdfRemoveHeaders", Options.RemoveHeaders, value => Options.RemoveHeaders = value,
            T("Omits repeated lines identified as headers or footers.", "Lässt wiederkehrende Zeilen am oberen und unteren Seitenrand aus.")), 7);
        AddSpaced(panel, OptionToggle(T("Join conservative PDF word breaks", "Eindeutige PDF-Worttrennungen verbinden"),
            "pdfDehyphenate", Options.Dehyphenate, value => Options.Dehyphenate = value,
            T("Joins words when a line break is likely to be a hyphenation break.", "Fügt Wörter bei wahrscheinlicher Silbentrennung zusammen.")), 7);
        AddSpaced(panel, OptionToggle(T("Include presentation notes", "Vortragsnotizen übernehmen"),
            "includeNotes", Options.IncludeNotes, value => Options.IncludeNotes = value,
            T("Copies speaker notes with the slides.", "Übernimmt Vortragsnotizen zusammen mit den Folien.")), 7);
        AddSpaced(panel, OptionToggle(T("Record source locations", "Quellpositionen erfassen"),
            "sourceMap", Options.SourceMap, value => Options.SourceMap = value,
            T("Links Markdown sections to source locations such as PDF pages.",
                "Verknüpft Markdown-Abschnitte mit Quellpositionen wie PDF-Seiten.")), 7);
        AddSpaced(panel, OptionToggle(T("Write conversion report", "Konvertierungsbericht schreiben"),
            "conversionReport", Options.Report, value => Options.Report = value,
            T("Saves tool details and warnings in a JSON file beside Markdown.",
                "Speichert verwendete Werkzeuge und Warnungen in einer JSON-Datei neben Markdown.")), 7);
        AddSpaced(panel, Labeled(T("Batch documents at once", "Gleichzeitige Dokumente"), Choice("batchJobs", Options.Jobs.ToString(),
            value => { Options.Jobs = int.Parse(value, System.Globalization.CultureInfo.InvariantCulture); OptionsChanged(); },
            T("Processes up to four documents at once. Higher values can use more memory.",
                "Verarbeitet bis zu vier Dokumente gleichzeitig. Höhere Werte benötigen eventuell mehr Speicher."),
            ("1", "1"), ("2", "2"), ("3", "3"), ("4", "4"))), 7);
        AddSpaced(panel, Text(T("Local OCR processes one image at a time.", "Die lokale OCR verarbeitet jeweils ein Bild."),
            Appearance.MutedKey, 11), 4);
        AddSpaced(panel, OptionToggle(T("Add YAML frontmatter", "Metadatenblock (YAML) hinzufügen"), "frontmatter",
            Options.Frontmatter, value => Options.Frontmatter = value,
            T("Adds details such as title, author or date in a block at the start of the Markdown file.",
                "Schreibt Titel, Urheber oder Datum in einen eigenen Block am Anfang der Markdown-Datei.")), 7);
        AddSpaced(panel, Labeled(T("Output", "Ausgabe"), Choice("outputLayout", Options.Textbundle ? "bundle" : "folder",
            value => { Options.Textbundle = value == "bundle"; OptionsChanged(); },
            T("Choose a plain folder or a .textbundle folder for compatible Markdown apps.",
                "Erstellt einen normalen Ordner oder einen .textbundle-Ordner für kompatible Markdown-Apps."),
            ("folder", T("Markdown folder", "Markdown-Ordner")), ("bundle", "Textbundle"))), 7);
        return panel;
    }

    private void ChooseDestination()
    {
        var picker = new OpenFolderDialog
        {
            Title = T("Choose Destination Folder", "Zielordner auswählen"),
            InitialDirectory = Directory.Exists(Options.Destination ?? selectedProfile?.OutputDirectory)
                ? (Options.Destination ?? selectedProfile?.OutputDirectory)! : "",
        };
        if (picker.ShowDialog(this) != true)
            return;
        Options.Destination = picker.FolderName;
        OptionsChanged();
        options.Content = BuildOptions();
    }

    private void OptionsChanged()
    {
        QueueSettingsSave();
        UpdateProfileNotice();
    }

    private static Grid Labeled(string title, FrameworkElement control)
    {
        var label = new Label
        {
            Content = Text(title, size: CompactFontSize), Target = control, Padding = new Thickness(0, 0, 9, 0),
            VerticalAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetLabeledBy(control, label);
        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        grid.Children.Add(label);
        Grid.SetColumn(control, 1);
        grid.Children.Add(control);
        return grid;
    }

    private static TextBox Entry(string value, string id, string help)
    {
        var input = new TextBox { Text = value, MinHeight = 26, ToolTip = help };
        AutomationProperties.SetAutomationId(input, id);
        AutomationProperties.SetHelpText(input, help);
        return input;
    }

    private sealed record ChoiceValue(string Value, string Title)
    {
        // UI Automation fragt den Namen auch vor dem Erzeugen des
        // visuellen ComboBoxItem ab, etwa bei geschlossener Auswahlliste.
        public override string ToString() => Title;
    }

    private static ComboBox CompactPicker(ComboBox picker)
    {
        picker.MinHeight = picker.Height = 21;
        picker.Padding = new Thickness(8, 0, 4, 0);
        picker.FontSize = CompactFontSize;
        if (!SystemParameters.HighContrast)
            picker.SetResourceReference(TemplateProperty, "PmtCompactChoice");
        picker.VerticalContentAlignment = VerticalAlignment.Center;
        picker.SetResourceReference(BackgroundProperty, "PmtPickerFace");
        picker.SetResourceReference(BorderBrushProperty, "PmtButtonBorder");
        picker.SetResourceReference(ForegroundProperty, "PmtText");
        return picker;
    }

    private static ComboBox Choice(string id, string selected, Action<string> change, string? help,
        params (string Value, string Title)[] entries)
    {
        var items = entries.Select(entry => new ChoiceValue(entry.Value, entry.Title)).ToArray();
        var control = new ComboBox
        {
            ItemsSource = items, DisplayMemberPath = nameof(ChoiceValue.Title),
            SelectedItem = items.FirstOrDefault(item => item.Value == selected) ?? items.FirstOrDefault(),
            ToolTip = help,
        };
        AutomationProperties.SetAutomationId(control, id);
        if (help != null)
            AutomationProperties.SetHelpText(control, help);
        control.SelectionChanged += (_, _) =>
        {
            if (control.SelectedItem is ChoiceValue choice)
                change(choice.Value);
        };
        return CompactPicker(control);
    }

    private CheckBox OptionToggle(string title, string id, bool value, Action<bool> change, string help)
    {
        var control = new CheckBox { Content = title, IsChecked = value, ToolTip = help, FontSize = CompactFontSize };
        control.SetResourceReference(StyleProperty, "PmtCheck");
        AutomationProperties.SetAutomationId(control, id);
        AutomationProperties.SetHelpText(control, help);
        control.Checked += (_, _) => { change(true); OptionsChanged(); };
        control.Unchecked += (_, _) => { change(false); OptionsChanged(); };
        return control;
    }

    private void ShowSettings()
    {
        if (!CanOpen)
            return;
        string language = preferences.Language;
        string appearance = preferences.Appearance;
        var panel = new StackPanel { Margin = new Thickness(20) };
        var dialog = Dialog(T("Settings", "Einstellungen"), 460, 152, panel);
        AutomationProperties.SetAutomationId(dialog, "settingsWindow");
        AddSpaced(panel, Labeled(T("Language", "Sprache"), Choice("appLanguage", language, value => language = value,
            null, ("system", T("System language", "Systemsprache")), ("en", "English"), ("de", "Deutsch"))));
        AddSpaced(panel, Labeled(T("Appearance", "Erscheinungsbild"), Choice("appAppearance", appearance,
            value => appearance = value, null, ("system", T("System", "System")), ("light", T("Light", "Hell")),
            ("dark", T("Dark", "Dunkel")))));
        var apply = ActionButton(T("Apply", "Übernehmen"), () => dialog.DialogResult = true, "applySettings");
        apply.IsDefault = true;
        var cancel = ActionButton(T("Cancel", "Abbrechen"), () => dialog.DialogResult = false);
        cancel.IsCancel = true;
        AddSpaced(panel, CenterRow(apply, cancel), 20);
        if (dialog.ShowDialog() != true)
            return;
        preferences.Language = language;
        preferences.Appearance = appearance;
        QueueSettingsSave();
        RefreshAppearance();
        Build();
    }

    private string? AskText(string title, string label, string value, Func<string, bool> valid, Window? owner = null)
    {
        var panel = new StackPanel { Margin = new Thickness(20) };
        var dialog = Dialog(title, 490, 260, panel);
        AutomationProperties.SetAutomationId(dialog, "textDialog");
        if (owner != null)
            dialog.Owner = owner;
        var input = Entry(value, "dialogValue", label);
        AddSpaced(panel, Labeled(label, input));
        var accept = ActionButton("OK", () => dialog.DialogResult = true, "dialogAccept");
        accept.IsEnabled = valid(input.Text.Trim());
        accept.IsDefault = true;
        input.TextChanged += (_, _) => accept.IsEnabled = valid(input.Text.Trim());
        var cancel = ActionButton(T("Cancel", "Abbrechen"), () => dialog.DialogResult = false);
        cancel.IsCancel = true;
        AddSpaced(panel, CenterRow(accept, cancel));
        dialog.Loaded += (_, _) => { input.Focus(); input.SelectAll(); };
        return dialog.ShowDialog() == true ? input.Text.Trim() : null;
    }
}
