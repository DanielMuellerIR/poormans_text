using System.Globalization;
using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using Microsoft.Win32;

namespace PoorMansText;

public sealed partial class MainWindow
{
    private sealed record SourceRow(int Number, string Title, string Detail, bool Available = true,
        bool Visible = true, bool VisibilityKnown = true, string? PreviewText = null, string[][]? PreviewCells = null);

    private sealed record ContentOverview(int Count, SourceRow[] Rows, HashSet<int> Unavailable,
        int? KnownThrough, JsonElement Identity, bool Limited, string[] Warnings);

    private async Task ChooseContentAsync()
    {
        if (!CanOpen)
            return;
        var picker = new OpenFileDialog
        {
            Title = T("Select Content", "Inhalte auswählen"),
            Filter = T("Documents|*.pdf;*.xlsx;*.xlsm;*.xltx;*.xltm;*.ods;*.xls;*.pptx;*.pptm;*.potx;*.odp;*.epub|All files|*.*",
                "Dokumente|*.pdf;*.xlsx;*.xlsm;*.xltx;*.xltm;*.ods;*.xls;*.pptx;*.pptm;*.potx;*.odp;*.epub|Alle Dateien|*.*"),
        };
        if (picker.ShowDialog(this) != true)
            return;

        string path = picker.FileName;
        var (overviewOption, selectionOption) = ConversionInput.OverviewOptions(path);
        var body = new DockPanel { Margin = new Thickness(20) };
        var dialog = Dialog(T("Select Content", "Inhalte auswählen"), 760, 640, body);
        AutomationProperties.SetAutomationId(dialog, "selectionWindow");
        dialog.Background = DialogAppearance.Background;
        dialog.MinWidth = 560;
        dialog.MinHeight = 470;
        var heading = new StackPanel();
        var title = Text(T("Select Content", "Inhalte auswählen"), size: 13, weight: FontWeights.Bold);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        heading.Children.Add(title);
        var filename = Text(Path.GetFileName(path), size: 13);
        filename.Foreground = DialogAppearance.Secondary;
        filename.ToolTip = path;
        filename.Margin = new Thickness(0, 14, 0, 15);
        filename.MaxHeight = 32;
        heading.Children.Add(filename);
        DockPanel.SetDock(heading, Dock.Top);
        body.Children.Add(heading);
        var actions = new StackPanel();
        KeyboardNavigation.SetTabIndex(actions, 1);
        KeyboardNavigation.SetTabNavigation(actions, KeyboardNavigationMode.Local);
        DockPanel.SetDock(actions, Dock.Bottom);
        body.Children.Add(actions);

        ContentOverview? overview = null;
        ContentSelection? selection = null;
        bool whole = false;
        bool syncing = false;
        bool working = false;
        CancellationTokenSource? read = null;
        CancellationTokenSource? previewRead = null;
        var checks = new List<(int Number, CheckBox Check)>();
        var status = Text("", size: 12);
        status.Foreground = DialogAppearance.Secondary;
        status.Margin = new Thickness(0, 16, 0, 16);
        AutomationProperties.SetAutomationId(status, "selectionValidation");
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        DockPanel.SetDock(status, Dock.Bottom);
        body.Children.Add(status);
        // Der Hinweis gehört zur Übersicht. Er bleibt auch nach einer Änderung
        // der Auswahl oder dem Speichern eines Profils über dem Status sichtbar.
        var limited = SelectionCaption(T("Overview limited. Enter source numbers above to select items beyond this list.",
            "Übersicht begrenzt. Weitere Einträge lassen sich oben über ihre Quellnummern auswählen."));
        limited.Visibility = Visibility.Collapsed;
        limited.Margin = new Thickness(0, 16, 0, 0);
        AutomationProperties.SetAutomationId(limited, "selectionLimited");
        DockPanel.SetDock(limited, Dock.Bottom);
        body.Children.Add(limited);
        var content = new StackPanel();
        var contentScroll = new ScrollViewer
        {
            Content = content, MinHeight = 80, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
        KeyboardNavigation.SetTabIndex(contentScroll, 0);
        KeyboardNavigation.SetTabNavigation(contentScroll, KeyboardNavigationMode.Local);
        var gallery = new Grid();
        gallery.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(3, GridUnitType.Star) });
        gallery.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2, GridUnitType.Star) });
        gallery.Children.Add(contentScroll);
        var preview = new DockPanel { Margin = new Thickness(12, 0, 0, 0) };
        var previewTitle = Text(T("Preview", "Vorschau"), weight: FontWeights.SemiBold);
        DockPanel.SetDock(previewTitle, Dock.Top);
        preview.Children.Add(previewTitle);
        var previewText = Text(T("Choose a preview next to a source item.", "Öffne die Vorschau neben einem Eintrag."),
            Appearance.SecondaryKey);
        previewText.Margin = new Thickness(0, 8, 0, 8);
        AutomationProperties.SetAutomationId(previewText, "selectionPreviewText");
        AutomationProperties.SetLiveSetting(previewText, AutomationLiveSetting.Polite);
        DockPanel.SetDock(previewText, Dock.Top);
        preview.Children.Add(previewText);
        var previewImage = new Image { Stretch = System.Windows.Media.Stretch.Uniform,
            VerticalAlignment = VerticalAlignment.Top };
        AutomationProperties.SetAutomationId(previewImage, "selectionPreviewImage");
        var previewBody = new Grid();
        previewBody.Children.Add(previewImage);
        var previewCells = new Grid { VerticalAlignment = VerticalAlignment.Top };
        previewBody.Children.Add(previewCells);
        preview.Children.Add(previewBody);
        Grid.SetColumn(preview, 1);
        gallery.Children.Add(preview);
        body.Children.Add(gallery);

        async Task PreviewRowAsync(SourceRow row)
        {
            previewRead?.Cancel();
            previewImage.Source = null;
            previewCells.Children.Clear();
            previewCells.RowDefinitions.Clear();
            previewCells.ColumnDefinitions.Clear();
            previewTitle.Text = row.Title;
            if (overviewOption != "--list-pages")
            {
                Announce(previewText, row.PreviewText ?? row.Detail);
                if (row.PreviewCells is not { Length: > 0 } cells)
                    return;
                int width = cells.Max(row => row.Length);
                for (int column = 0; column < width; column++)
                    previewCells.ColumnDefinitions.Add(new ColumnDefinition());
                for (int line = 0; line < cells.Length; line++)
                {
                    previewCells.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                    for (int column = 0; column < cells[line].Length; column++)
                    {
                        var cell = new Border
                        {
                            BorderBrush = DialogAppearance.Border, BorderThickness = new Thickness(0, 0, 1, 1),
                            Background = DialogAppearance.Field, Padding = new Thickness(5),
                            Child = Text(cells[line][column], size: 12),
                        };
                        Grid.SetRow(cell, line);
                        Grid.SetColumn(cell, column);
                        previewCells.Children.Add(cell);
                    }
                }
                return;
            }
            if (overview?.Identity is not { ValueKind: JsonValueKind.Object } identity
                || identity.String("sha256") is not { } hash
                || identity.Field("byteCount") is not { ValueKind: JsonValueKind.Number } bytes
                || !bytes.TryGetInt64(out long size))
                return;
            using var cancellation = new CancellationTokenSource();
            previewRead = cancellation;
            Announce(previewText, T("Rendering page…", "Seite wird gerendert…"));
            try
            {
                var raster = await PreviewData.RasterAsync(Cli, path, "page", row.Number, hash, size, cancellation.Token);
                cancellation.Token.ThrowIfCancellationRequested();
                if (raster == null)
                    throw new InvalidDataException(T("The selected page could not be verified and displayed.",
                        "Die gewählte Seite konnte nicht verifiziert und angezeigt werden."));
                previewImage.Source = PreviewData.Decode(raster);
                AutomationProperties.SetName(previewImage, row.Title);
                Announce(previewText, "");
            }
            catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
            catch (Exception error) when (IsOperationError(error))
            {
                Announce(previewText, DescribeError(error));
            }
            finally
            {
                if (previewRead == cancellation)
                    previewRead = null;
            }
        }

        var positions = Entry("", "selectionPositions", T("Enter source numbers or ranges such as 1,3-5. Ctrl+Shift+S saves the selection as a profile.",
            "Gib Quellnummern oder Bereiche wie 1,3-5 ein. Strg+Umschalt+S speichert die Auswahl als Profil."));
        var cells = Entry("", "selectionCells", T("A1 ranges separated by commas. Leave empty for whole sheets.",
            "A1-Bereiche mit Kommas trennen. Leer lassen für ganze Tabellenblätter."));
        var notes = new CheckBox { Content = T("Include presentation notes", "Präsentationsnotizen übernehmen"),
            IsChecked = Options.IncludeNotes };
        notes.SetResourceReference(StyleProperty, "PmtCheck");
        AutomationProperties.SetAutomationId(notes, "selectionNotes");
        bool spreadsheets = selectionOption == "--sheets";
        bool slides = selectionOption == "--slides";
        var more = new StackPanel();
        content.Children.Add(more);
        more.Children.Add(SelectionEntry(T("Source numbers", "Quellnummern"), positions));
        var all = DialogAppearance.Compact(ActionButton(T("All", "Alle"), () =>
        {
            if (overview != null)
                positions.Text = AllPositions(overview);
        }, "selectionAll", T("Selects all available source positions.", "Wählt alle verfügbaren Quellpositionen aus.")));
        var none = DialogAppearance.Compact(ActionButton(T("None", "Keine"), () => positions.Clear(),
            "selectionNone", T("Clears the selection.", "Hebt die Auswahl auf.")));
        var selections = new WrapPanel();
        all.Margin = none.Margin = new Thickness(0, 0, 8, 0);
        selections.Children.Add(all);
        selections.Children.Add(none);
        var visible = DialogAppearance.Compact(ActionButton(T("Visible Sheets", "Sichtbare Blätter"), () =>
        {
            if (overview != null)
                positions.Text = EncodePositions(overview.Rows.Where(row => row.Available && row.Visible).Select(row => row.Number));
        }, "selectionVisibleSheets", T("Selects sheets marked visible in the document.",
            "Wählt die im Dokument als sichtbar markierten Blätter aus.")));
        if (spreadsheets)
            selections.Children.Add(visible);
        void SelectMatching(Func<int, bool> predicate)
        {
            if (overview is not { } current)
                return;
            int through = current.KnownThrough ?? current.Count;
            positions.Text = EncodePositions(Enumerable.Range(1, through)
                .Where(number => !current.Unavailable.Contains(number) && predicate(number)));
        }
        var invert = ActionButton(T("Invert", "Umkehren"), () =>
        {
            if (overview == null || ParsePositions(positions.Text, overview.Count, overview.Unavailable,
                    overview.KnownThrough) is not { } current)
                return;
            SelectMatching(number => !current.Contains(number));
        }, "selectionInvert", T("Selects all available items that are currently unchecked.",
            "Wählt alle verfügbaren Einträge, die zurzeit abgewählt sind."));
        var even = ActionButton(T("Even", "Gerade"), () => SelectMatching(number => number % 2 == 0),
            "selectionEven", T("Selects even source numbers.", "Wählt gerade Quellnummern aus."));
        var odd = ActionButton(T("Odd", "Ungerade"), () => SelectMatching(number => number % 2 == 1),
            "selectionOdd", T("Selects odd source numbers.", "Wählt ungerade Quellnummern aus."));
        foreach (var button in new[] { invert, even, odd })
        {
            DialogAppearance.Compact(button);
            button.Margin = new Thickness(0, 0, 8, 4);
            selections.Children.Add(button);
        }
        AddSpaced(more, selections, 10);
        if (spreadsheets)
        {
            AddSpaced(more, SelectionEntry(T("Cell ranges", "Zellbereiche"), cells), 9);
            var cellHint = SelectionCaption(T(
                "Ranges apply to every selected sheet. Merged cells and formulas keep the converter's existing limits.",
                "Die Bereiche gelten für jedes gewählte Blatt. Für Verbundzellen und Formeln gelten die bisherigen Grenzen des Konverters."));
            AddSpaced(more, cellHint, 10);
        }
        if (slides)
            AddSpaced(more, notes, 9);
        more.Visibility = Visibility.Collapsed;
        var rows = new StackPanel { Margin = new Thickness(1, 17, 1, 1) };
        content.Children.Add(rows);
        var contentNotice = SelectionCaption("");
        contentNotice.Visibility = Visibility.Collapsed;
        content.Children.Add(contentNotice);

        actions.Children.Add(DialogAppearance.Divider());
        var again = DialogAppearance.Compact(ActionButton(T("Read Again", "Erneut einlesen"), () => { }, "selectionReadAgain",
            T("Reads the current source overview again.", "Liest die Übersicht des Quelldokuments erneut ein.")));
        var save = new MenuItem { Header = T("Save Selection as Profile…", "Auswahl als Profil speichern…"),
            InputGestureText = T("Ctrl+Shift+S", "Strg+Umschalt+S"), IsEnabled = false };
        AutomationProperties.SetAutomationId(save, "selectionSaveProfile");
        positions.ContextMenu = new ContextMenu();
        positions.ContextMenu.Items.Add(new MenuItem { Command = ApplicationCommands.Cut, CommandTarget = positions });
        positions.ContextMenu.Items.Add(new MenuItem { Command = ApplicationCommands.Copy, CommandTarget = positions });
        positions.ContextMenu.Items.Add(new MenuItem { Command = ApplicationCommands.Paste, CommandTarget = positions });
        positions.ContextMenu.Items.Add(new Separator());
        positions.ContextMenu.Items.Add(save);
        var finish = DialogAppearance.Compact(ActionButton(T("Import Complete Document", "Dokument vollständig importieren"), () =>
        {
            whole = true;
            dialog.DialogResult = true;
        }, "selectionComplete"));
        AddSpaced(actions, SelectionActions(again, finish), 16);
        var stop = DialogAppearance.Compact(ActionButton(T("Cancel", "Abbrechen"),
            () => dialog.DialogResult = false, "selectionCancel"));
        stop.IsCancel = true;
        var start = DialogAppearance.Compact(ActionButton(T("Convert Selection", "Auswahl umwandeln"),
            () => dialog.DialogResult = true, "selectionConvert"));
        start.IsDefault = true;
        AddSpaced(actions, SelectionActions(stop, start), 16);
        var saveCommand = new RoutedCommand();
        dialog.InputBindings.Add(new KeyBinding(saveCommand, Key.S, ModifierKeys.Control | ModifierKeys.Shift));
        dialog.CommandBindings.Add(new CommandBinding(saveCommand, async (_, _) => await SaveSelectionAsync(),
            (_, e) => e.CanExecute = save.IsEnabled));

        void RefreshSelection()
        {
            if (overview == null || syncing)
                return;
            var numbers = ParsePositions(positions.Text, overview.Count, overview.Unavailable, overview.KnownThrough);
            var ranges = ParseCellRanges(cells.Text);
            syncing = true;
            foreach (var (number, check) in checks)
                check.IsChecked = numbers?.Contains(number) == true;
            syncing = false;
            selection = numbers is { Count: > 0 } && ranges != null
                ? new ContentSelection(selectionOption!, EncodePositions(numbers), ranges, slides ? notes.IsChecked : null)
                    { SourceIdentity = overview.Identity }
                : null;
            bool verified = overview.Identity.ValueKind == JsonValueKind.Object
                && overview.Identity.String("sha256") != null
                && overview.Identity.Field("byteCount").ValueKind == JsonValueKind.Number;
            start.IsEnabled = save.IsEnabled = selection != null && verified && !working;
            string message = !verified
                ? T("The source could not be verified. Read the content overview again.",
                    "Die Quelle konnte nicht verifiziert werden. Die Inhaltsübersicht erneut einlesen.")
                : numbers == null
                ? T("Enter available source numbers or ranges, for example 1,3-5.",
                    "Gib verfügbare Quellnummern oder Bereiche ein, zum Beispiel 1,3-5.")
                : ranges == null
                ? T("Enter ascending cell ranges, for example A1:C8,E2.",
                    "Gib aufsteigende Zellbereiche ein, zum Beispiel A1:C8,E2.")
                : T($"{numbers.Count} of {overview.Count} selected", $"{numbers.Count} von {overview.Count} ausgewählt");
            if (!verified || numbers == null || ranges == null)
                status.SetResourceReference(ForegroundProperty, Appearance.ErrorKey);
            else
                status.Foreground = DialogAppearance.Secondary;
            Announce(status, message);
        }

        async Task ReadOverviewAsync()
        {
            if (working)
                return;
            previewRead?.Cancel();
            previewImage.Source = null;
            previewCells.Children.Clear();
            previewTitle.Text = T("Preview", "Vorschau");
            Announce(previewText, T("Choose a preview next to a source item.", "Öffne die Vorschau neben einem Eintrag."));
            overview = null;
            selection = null;
            rows.Children.Clear();
            checks.Clear();
            contentNotice.Text = "";
            contentNotice.Visibility = limited.Visibility = Visibility.Collapsed;
            status.Foreground = DialogAppearance.Secondary;
            start.IsEnabled = save.IsEnabled = finish.IsEnabled = again.IsEnabled = false;
            more.Visibility = Visibility.Collapsed;
            if (overviewOption == null)
            {
                contentNotice.Visibility = Visibility.Visible;
                contentNotice.Text = T("This format supports complete import only.", "Dieses Format unterstützt nur den vollständigen Import.");
                finish.IsEnabled = true;
                return;
            }
            working = true;
            using var cancellation = new CancellationTokenSource();
            read = cancellation;
            Announce(status, T("Reading content overview…", "Inhaltsübersicht wird gelesen…"));
            try
            {
                var response = await Cli.RunAsync([overviewOption, "--json", "--", path], cancellation.Token);
                cancellation.Token.ThrowIfCancellationRequested();
                if (!response.Ok)
                    throw new InvalidDataException(response.Error.Length > 0 ? response.Error
                        : T("The content overview is unavailable.", "Die Inhaltsübersicht ist nicht verfügbar."));
                overview = CreateOverview(overviewOption, response.Data);
                limited.Visibility = overview.Limited ? Visibility.Visible : Visibility.Collapsed;
                foreach (var row in overview.Rows)
                {
                    var labels = new StackPanel();
                    var rowTitle = Text(row.Title, size: CompactFontSize, weight: FontWeights.Medium);
                    rowTitle.LineStackingStrategy = LineStackingStrategy.BlockLineHeight;
                    rowTitle.LineHeight = 16;
                    labels.Children.Add(rowTitle);
                    if (row.Detail.Length != 0)
                        AddSpaced(labels, SelectionCaption(row.Detail), 3);
                    var check = new CheckBox
                    {
                        Content = labels, IsEnabled = row.Available, HorizontalContentAlignment = HorizontalAlignment.Stretch,
                        VerticalContentAlignment = VerticalAlignment.Top, MinHeight = 16,
                    };
                    check.SetResourceReference(StyleProperty, "PmtCheck");
                    AutomationProperties.SetName(check, row.Detail.Length == 0 ? row.Title : $"{row.Title} · {row.Detail}");
                    void Toggle(object sender, RoutedEventArgs e)
                    {
                        if (syncing || overview == null)
                            return;
                        var selected = ParsePositions(positions.Text, overview.Count, overview.Unavailable,
                            overview.KnownThrough) ?? [];
                        if (check.IsChecked == true)
                            selected.Add(row.Number);
                        else
                            selected.Remove(row.Number);
                        positions.Text = EncodePositions(selected);
                    }
                    check.Checked += Toggle;
                    check.Unchecked += Toggle;
                    checks.Add((row.Number, check));
                    var rowBody = new DockPanel();
                    var show = DialogAppearance.Compact(AsyncButton(T("Preview", "Vorschau"), () => PreviewRowAsync(row),
                        $"selectionPreview{row.Number}", T($"Preview {row.Title}", $"Vorschau für {row.Title}")));
                    show.IsEnabled = row.Available;
                    show.VerticalAlignment = VerticalAlignment.Top;
                    show.Margin = new Thickness(6, 0, 0, 0);
                    DockPanel.SetDock(show, Dock.Right);
                    rowBody.Children.Add(show);
                    rowBody.Children.Add(check);
                    var item = new Border
                    {
                        Background = DialogAppearance.SelectionRow, CornerRadius = new CornerRadius(6),
                        Child = rowBody, Padding = new Thickness(8),
                    };
                    AddSpaced(rows, item, 4);
                }
                visible.IsEnabled = overview.Rows.All(row => !row.Available || row.VisibilityKnown);
                more.Visibility = overview.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
                positions.Text = AllPositions(overview);
                cells.Clear();
                notes.IsChecked = Options.IncludeNotes;
                // Längere Diagnosen müssen im scrollbaren Bereich bleiben.
                // Sonst verdrängen sie bei kleinen Fenstern die Inhaltsliste.
                var notices = new List<string>();
                if (selectionOption == "--epub-chapters")
                {
                    notices.Add(T("Chapters select whole spine files. Navigation fragments are for orientation only.",
                        "Kapitel wählen ganze Dateien der Spine-Lesereihenfolge. Navigationsfragmente dienen nur zur Orientierung."));
                    if (response.Data.IsTrue("navigationTruncated"))
                        notices.Add(T("Navigation overview limited.", "Navigationsübersicht begrenzt."));
                }
                notices.AddRange(overview.Warnings);
                if (notices.Count > 0)
                {
                    contentNotice.Text = string.Join(Environment.NewLine, notices);
                    contentNotice.Margin = new Thickness(0, 16, 0, 0);
                    contentNotice.Visibility = Visibility.Visible;
                }
            }
            catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
            catch (Exception error) when (IsOperationError(error))
            {
                Announce(status, DescribeError(error));
            }
            finally
            {
                read = null;
                working = false;
                again.IsEnabled = finish.IsEnabled = !cancellation.IsCancellationRequested;
                RefreshSelection();
            }
        }

        positions.TextChanged += (_, _) => RefreshSelection();
        cells.TextChanged += (_, _) => RefreshSelection();
        notes.Checked += (_, _) => RefreshSelection();
        notes.Unchecked += (_, _) => RefreshSelection();
        again.Click += async (_, _) => await ReadOverviewAsync();
        async Task SaveSelectionAsync()
        {
            if (working || selection is not { } current)
                return;
            string? name = AskText(T("Save Profile", "Profil speichern"), T("Profile name", "Profilname"), "",
                value => value.Length > 0, dialog);
            if (name == null)
                return;
            working = true;
            RefreshSelection();
            try
            {
                await SaveProfileAsync(name, path, current);
                await RefreshProfilesAsync();
                Announce(status, T($"Profile “{name}” saved.", $"Profil „{name}“ gespeichert."));
            }
            catch (Exception error) when (IsOperationError(error))
            {
                MessageBox.Show(dialog, DescribeError(error), Title, MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                working = false;
                start.IsEnabled = save.IsEnabled = selection != null;
            }
        }
        save.Click += async (_, _) => await SaveSelectionAsync();
        dialog.Closed += (_, _) =>
        {
            read?.Cancel();
            previewRead?.Cancel();
        };
        dialog.Loaded += async (_, _) =>
        {
            await ReadOverviewAsync();
            if (dialog.IsActive && overview != null
                && (Keyboard.FocusedElement is not FrameworkElement focused || focused == dialog || focused == stop))
                positions.Focus();
        };
        inspecting = true;
        RefreshEnablement();
        bool? accepted;
        try { accepted = dialog.ShowDialog(); }
        finally
        {
            inspecting = false;
            RefreshEnablement();
        }
        if (accepted == true)
            await ConvertAsync([path], whole ? null : selection, importCompleteDocument: whole);
    }

    private static Grid SelectionActions(Button left, Button right)
    {
        var row = new Grid();
        left.MinHeight = right.MinHeight = left.Height = right.Height = 20;
        left.HorizontalAlignment = HorizontalAlignment.Left;
        right.HorizontalAlignment = HorizontalAlignment.Right;
        row.Children.Add(left);
        row.Children.Add(right);
        return row;
    }

    private static TextBlock SelectionCaption(string value)
    {
        var caption = Text(value, size: 11);
        caption.Foreground = DialogAppearance.Secondary;
        // Dieselbe Zeilenhöhe gilt für Detailtext und mehrzeilige EPUB-Navigation.
        caption.LineStackingStrategy = LineStackingStrategy.BlockLineHeight;
        caption.LineHeight = 13;
        return caption;
    }

    private static FrameworkElement SelectionEntry(string title, TextBox input)
    {
        var stack = new StackPanel();
        var label = new Label
        {
            Content = Text(title, size: 12, weight: FontWeights.Medium),
            Target = input, Padding = new Thickness(0),
        };
        AutomationProperties.SetLabeledBy(input, label);
        stack.Children.Add(label);
        input.MinHeight = input.Height = 21;
        input.Padding = new Thickness(8, 0, 8, 0);
        input.Background = DialogAppearance.Field;
        input.BorderBrush = DialogAppearance.Border;
        AddSpaced(stack, input, 10);
        return stack;
    }

    private static string AllPositions(ContentOverview overview)
    {
        int count = overview.KnownThrough ?? overview.Count;
        return count == 0 ? "" : overview.Unavailable.Count == 0
            ? FormattableString.Invariant($"1-{count}")
            : EncodePositions(Enumerable.Range(1, count).Where(number => !overview.Unavailable.Contains(number)));
    }

    private ContentOverview CreateOverview(string mode, JsonElement data)
    {
        int count;
        bool limited;
        int? knownThrough = null;
        var unavailable = new HashSet<int>();
        SourceRow[] rows;
        var warnings = data.Array("diagnostics").Select(item => item.String("message")).OfType<string>().ToArray();
        switch (mode)
        {
            case "--list-pages":
                var pdf = data.Field("pdf");
                count = pdf.Number("pageCount");
                if (count < 0 || count > 1_000_000)
                    throw new InvalidDataException(T("Invalid PDF page count.", "Ungültige PDF-Seitenzahl."));
                var labels = pdf.Array("pages").Where(item => item.String("label") != null)
                    .GroupBy(item => item.Number("number")).ToDictionary(items => items.Key, items => items.First().String("label")!);
                rows = Enumerable.Range(1, Math.Min(count, 500)).Select(number =>
                    new SourceRow(number, T($"Page {number}", $"Seite {number}"),
                        labels.GetValueOrDefault(number, number.ToString(CultureInfo.InvariantCulture)))).ToArray();
                return new ContentOverview(count, rows, unavailable, null, pdf.Field("sourceIdentity"), count > rows.Length, warnings);
            case "--list-sheets":
                var previews = data.Array("previews").GroupBy(item => item.Number("sheetIndex"))
                    .ToDictionary(items => items.Key, items => items.First().Array("rows").Take(4)
                        .Select(line => line.ValueKind == JsonValueKind.Array
                            ? line.EnumerateArray().Take(4).Select(cell => cell.AsString() ?? "").ToArray() : []).ToArray());
                rows = data.Array("sheets").Select(sheet =>
                {
                    var number = sheet.Number("index");
                    var visibility = sheet.String("visibility");
                    string detail = visibility switch
                    {
                        "visible" => T("visible", "Sichtbar"), "hidden" => T("hidden", "Versteckt"),
                        "veryHidden" => T("veryHidden", "Sehr versteckt"), _ => T("unknown", "Unbekannt"),
                    };
                    bool available = sheet.IsTrue("isReadable");
                    if (!available)
                        detail += " · " + T("Unavailable sheet type", "Nicht lesbare Blattart");
                    return new SourceRow(number, $"{number} · {sheet.String("name")}", detail, available,
                        visibility == "visible", visibility != "unknown", PreviewCells: previews.GetValueOrDefault(number));
                }).ToArray();
                count = rows.Length;
                limited = false;
                break;
            case "--list-slides":
                rows = data.Array("slides").Select(slide =>
                {
                    var number = slide.Number("number");
                    string body = string.Join(Environment.NewLine, slide.Array("bodyPreview").Take(3)
                        .Select(line => line.AsString()).OfType<string>());
                    return new SourceRow(number, $"{number} · {slide.String("title") ?? T("Untitled slide", "Folie ohne Titel")}",
                        slide.IsTrue("hasNotes") ? T("Notes container present (may be empty)", "Notizcontainer vorhanden (kann leer sein)") : "",
                        PreviewText: body.Length > 0 ? body : null);
                }).ToArray();
                count = data.Number("slideCount");
                limited = data.IsTrue("slidesTruncated");
                break;
            default:
                var navigation = data.Array("navigation").ToLookup(entry => entry.Number("chapter"));
                rows = data.Array("chapters").Select(chapter =>
                {
                    var number = chapter.Number("number");
                    var path = chapter.String("path") ?? "";
                    var title = chapter.String("title") ?? path;
                    var links = string.Join(Environment.NewLine, navigation[number].Select(entry =>
                        new string(' ', Math.Clamp(entry.Number("depth"), 0, 8) * 2) + entry.String("title")
                        + (entry.String("fragment") is { } fragment ? $" #{fragment}" : "")));
                    string detail = T(chapter.IsTrue("isLinear") ? "Primary content" : "Supplementary content",
                        chapter.IsTrue("isLinear") ? "Primärer Inhalt" : "Ergänzender Inhalt") + " · " + path;
                    if (links.Length > 0)
                        detail += Environment.NewLine + links;
                    return new SourceRow(number, $"{number} · {title}", detail, chapter.IsTrue("isReadable"));
                }).ToArray();
                count = data.Number("chapterCount");
                limited = data.IsTrue("chaptersTruncated");
                if (data.Field("unavailableChapterNumbers").ValueKind == JsonValueKind.Array)
                    unavailable.UnionWith(data.Array("unavailableChapterNumbers").Select(item => item.GetInt32()));
                else if (data.IsTrue("chaptersTruncated"))
                    knownThrough = rows.LastOrDefault()?.Number ?? 0;
                break;
        }
        if (count < 0 || count > 1_000_000)
            throw new InvalidDataException(T("Invalid content count.", "Ungültige Anzahl von Inhalten."));
        unavailable.UnionWith(rows.Where(row => !row.Available).Select(row => row.Number));
        return new ContentOverview(count, rows, unavailable, knownThrough, data.Field("sourceIdentity"), limited, warnings);
    }

    private static SortedSet<int>? ParsePositions(string input, int count, HashSet<int> unavailable, int? knownThrough)
    {
        var result = new SortedSet<int>();
        if (string.IsNullOrWhiteSpace(input))
            return result;
        if (input.Length > 65_536)
            return null;
        var fields = input.Split(',', 1025);
        if (fields.Length > 1024)
            return null;
        var ranges = new List<(int Lower, int Upper)>();
        foreach (var field in fields)
        {
            var bounds = field.Split('-', 3, StringSplitOptions.TrimEntries);
            if (bounds.Length > 2 || !PositionNumber(bounds[0], out int lower)
                || !PositionNumber(bounds[^1], out int upper) || lower < 1 || upper < lower
                || upper > (knownThrough ?? count))
                return null;
            ranges.Add((lower, upper));
        }
        // Zusammenfassen vor der Auflösung vermeidet wiederholte Arbeit bei überlappenden Bereichen.
        int last = 0;
        foreach (var (lower, upper) in ranges.OrderBy(range => range.Lower))
        {
            for (int position = Math.Max(last + 1, lower); position <= upper; position++)
            {
                if (unavailable.Contains(position))
                    return null;
                result.Add(position);
            }
            last = Math.Max(last, upper);
        }
        return result;
    }

    private static bool PositionNumber(string value, out int number) =>
        int.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out number);

    private static string EncodePositions(IEnumerable<int> values)
    {
        var ranges = new List<string>();
        int start = 0;
        int end = 0;
        void AddRange()
        {
            if (start > 0)
                ranges.Add(start == end ? FormattableString.Invariant($"{start}") : FormattableString.Invariant($"{start}-{end}"));
        }
        foreach (int value in values)
        {
            if (start == 0 || value != end + 1)
            {
                AddRange();
                start = value;
            }
            end = value;
        }
        AddRange();
        return string.Join(",", ranges);
    }

    private static readonly Regex Cell = new(@"^([A-Za-z]{1,3})([1-9][0-9]{0,6})$", RegexOptions.CultureInvariant);

    private static string[]? ParseCellRanges(string value)
    {
        if (string.IsNullOrWhiteSpace(value))
            return [];
        var ranges = value.Split(',', 65, StringSplitOptions.TrimEntries);
        if (ranges.Length > 64)
            return null;
        foreach (var range in ranges)
        {
            var cells = range.Split(':', 3);
            if (cells.Length > 2 || !ParseCell(cells[0], out var first) || !ParseCell(cells[^1], out var last)
                || first.Row > last.Row || first.Column > last.Column)
                return null;
        }
        return ranges;
    }

    private static bool ParseCell(string value, out (int Row, int Column) address)
    {
        var match = Cell.Match(value);
        int row = 0;
        int column = 0;
        if (match.Success)
        {
            _ = PositionNumber(match.Groups[2].Value, out row);
            foreach (char letter in match.Groups[1].Value.ToUpperInvariant())
                column = column * 26 + letter - 'A' + 1;
        }
        address = (row, column);
        return row is >= 1 and <= 1_000_000 && column is >= 1 and <= 16_384;
    }
}
