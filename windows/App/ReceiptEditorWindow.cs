using System.IO;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;

namespace PoorMansText;

internal sealed partial class ReceiptEditorWindow : ReceiptWindow
{
    private readonly List<string> documents;
    private readonly Dictionary<string, ReceiptIdentity> identities = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, Dictionary<string, string>> corrections = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, Dictionary<string, int>> candidateSelections = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<ReceiptRule> rejected = [];
    private readonly SemaphoreSlim jobGate = new(1, 1);
    private readonly DispatcherTimer debounce = new() { Interval = TimeSpan.FromMilliseconds(350) };
    private readonly ReceiptCanvas canvas;
    private readonly TextBlock sourceTitle;
    private readonly TextBlock sourceStatus;
    private readonly TextBlock jobStatus;
    private readonly TextBlock maskName;
    private readonly TextBox partner;
    private readonly TextBox documentType;
    private readonly StackPanel documentNavigation;
    private readonly StackPanel pageNavigation;
    private readonly StackPanel selectionPanel = new();
    private readonly StackPanel suggestionsPanel = new();
    private readonly StackPanel fieldsPanel = new();
    private readonly StackPanel invoicePanel = new();
    private readonly Button suggestMask;
    private readonly TextBlock maskSuggestionStatus;
    private readonly Button compareDocuments;
    private readonly Dictionary<string, StackPanel> valuesPanels = new(StringComparer.OrdinalIgnoreCase);
    private readonly Button previousPage;
    private readonly Button nextPage;
    private readonly Button previousDocument;
    private readonly Button nextDocument;
    private readonly MenuItem coordinates;
    private readonly MenuItem reread;
    private readonly Button retryPreview;
    private readonly Button saveMask;
    private readonly Button loadMask;
    private readonly Button reloadMask;
    private readonly Button previewJson;
    private readonly Button exportJson;
    private readonly Button cancelJob;
    private readonly TextBlock pagePosition;
    private readonly TextBlock documentPosition;
    private readonly FrameworkElement selectionGroup;
    private readonly FrameworkElement suggestionsGroup;
    private ReceiptMask mask;
    private ReceiptPage[] pages = [];
    private ReceiptField[] suggestions = [];
    private ReceiptValue[] suggestedValues = [];
    private Dictionary<string, ReceiptValue> values = new(StringComparer.OrdinalIgnoreCase);
    private ReceiptEvidence[] marks = [];
    private JsonElement result;
    private ReceiptRectangle? selection;
    private CancellationTokenSource? active;
    private int documentIndex;
    private int pageIndex;
    private bool pageReady;
    private bool reviewOnly;
    private bool applyingMask;
    private bool closing;
    private int revision;
    private string? maskPath;
    private readonly string? reviewOutput;
    private string SourcePath => documents[documentIndex];
    private ReceiptIdentity? Identity => identities.GetValueOrDefault(SourcePath);

    internal ReceiptEditorWindow(MainWindow main, string input, ReceiptMask? initialMask = null, string? initialMaskPath = null,
        string? reviewOutput = null) : base(main)
    {
        Title = T("Receipt Data", "Belegdaten");
        Width = 1100;
        Height = 720;
        MinWidth = 750;
        MinHeight = 530;
        AutomationProperties.SetAutomationId(this, "receiptEditor");
        documents = [input];
        mask = initialMask == null ? ReceiptMask.Empty() : initialMask with { Fields = [.. initialMask.Fields] };
        maskPath = initialMaskPath;
        this.reviewOutput = reviewOutput;

        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 360 });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 389 });
        Content = grid;
        var left = new DockPanel { Margin = new Thickness(16) };
        grid.Children.Add(left);
        var splitter = new GridSplitter { Width = 1, HorizontalAlignment = HorizontalAlignment.Stretch,
            ResizeDirection = GridResizeDirection.Columns, Background = DialogAppearance.Splitter };
        AutomationProperties.SetName(splitter, T("Resize source and fields", "Größe von Quelle und Feldern ändern"));
        Grid.SetColumn(splitter, 1);
        grid.Children.Add(splitter);
        var right = new DockPanel();
        Grid.SetColumn(right, 2);
        grid.Children.Add(right);

        var sourceControls = new StackPanel();
        DockPanel.SetDock(sourceControls, Dock.Top);
        left.Children.Add(sourceControls);
        var top = new DockPanel();
        var zoom = Row(ZoomButton(false, () => canvas!.ChangeZoom(-1)),
            Button(T("Fit", "Einpassen"), () => canvas!.ChangeZoom(0), "receiptZoomFit",
                T("Fits the PDF page to the preview width.", "Passt die PDF-Seite an die Breite der Vorschau an.")),
            ZoomButton(true, () => canvas!.ChangeZoom(1)));
        DockPanel.SetDock(zoom, Dock.Right);
        top.Children.Add(zoom);
        sourceTitle = MainWindow.Text("", size: 13, weight: FontWeights.Bold);
        sourceTitle.TextWrapping = TextWrapping.NoWrap;
        sourceTitle.TextTrimming = TextTrimming.CharacterEllipsis;
        sourceTitle.Margin = new Thickness(0, 0, 7, 0);
        top.Children.Add(sourceTitle);
        Add(sourceControls, top);

        previousDocument = AsyncButton("‹", () => VisitDocumentAsync(documentIndex - 1), "receiptPreviousDocument",
            T("Test the same mask on the previous PDF", "Dieselbe Maske am vorherigen PDF prüfen"));
        nextDocument = AsyncButton("›", () => VisitDocumentAsync(documentIndex + 1), "receiptNextDocument",
            T("Test the same mask on the next PDF", "Dieselbe Maske am nächsten PDF prüfen"));
        documentPosition = Text("", Appearance.SecondaryKey, 11);
        var addTests = AsyncButton(T("Add Test PDFs…", "Prüf-PDFs hinzufügen…"), AddTestDocumentsAsync, "receiptAddTests",
            T("Adds receipts for testing the same extraction mask.", "Fügt Belege hinzu, um dieselbe Maske zu prüfen."));
        var documentBar = new DockPanel();
        documentNavigation = Row(previousDocument, documentPosition, nextDocument);
        DockPanel.SetDock(documentNavigation, Dock.Right);
        documentBar.Children.Add(documentNavigation);
        DockPanel.SetDock(addTests, Dock.Left);
        documentBar.Children.Add(addTests);

        previousPage = AsyncButton("‹", () => VisitPageAsync(pageIndex - 1), "receiptPreviousPage",
            T("Previous page", "Vorherige Seite"));
        nextPage = AsyncButton("›", () => VisitPageAsync(pageIndex + 1), "receiptNextPage",
            T("Next page", "Nächste Seite"));
        pagePosition = Text("", Appearance.SecondaryKey, 11);
        pageNavigation = Row(previousPage, pagePosition, nextPage);
        pageNavigation.Margin = new Thickness(8, 0, 0, 0);
        pageNavigation.HorizontalAlignment = HorizontalAlignment.Left;
        documentBar.Children.Add(pageNavigation);
        Add(sourceControls, documentBar, 7);
        compareDocuments = AsyncButton(T("Compare Test PDFs…", "Prüf-PDFs vergleichen…"), CompareDocumentsAsync,
            "receiptCompareDocuments",
            T("Counts confirmed, missing, and ambiguous fields across the test PDFs.",
                "Zählt eindeutige, fehlende und mehrdeutige Feldtreffer in allen Prüf-PDFs."));
        compareDocuments.HorizontalAlignment = HorizontalAlignment.Left;
        Add(sourceControls, compareDocuments, 6);

        sourceStatus = Text("", Appearance.SecondaryKey, 11);
        AutomationProperties.SetLiveSetting(sourceStatus, AutomationLiveSetting.Polite);
        AutomationProperties.SetAutomationId(sourceStatus, "receiptSourceStatus");
        sourceStatus.Margin = new Thickness(0, 6, 0, 0);
        DockPanel.SetDock(sourceStatus, Dock.Bottom);
        left.Children.Add(sourceStatus);
        retryPreview = AsyncButton(T("Read Again", "Erneut einlesen"), ReadAgainAsync, "receiptReadAgain");
        retryPreview.HorizontalAlignment = HorizontalAlignment.Left;
        retryPreview.Visibility = Visibility.Collapsed;
        DockPanel.SetDock(retryPreview, Dock.Bottom);
        left.Children.Add(retryPreview);
        canvas = new ReceiptCanvas(T("PDF word and region selection", "PDF-Wort- und Bereichsauswahl"),
            T("Click a word or drag a region. Arrow keys select words. Ctrl+G opens coordinates.",
                "Klicke auf ein Wort oder ziehe einen Bereich auf. Pfeiltasten wählen Wörter. Strg+G öffnet die Koordinaten."));
        coordinates = new MenuItem { Header = T("Enter Coordinates…", "Koordinaten eingeben…"), InputGestureText = T("Ctrl+G", "Strg+G") };
        AutomationProperties.SetAutomationId(coordinates, "receiptCoordinates");
        coordinates.Click += (_, _) => ShowCoordinates();
        reread = new MenuItem { Header = T("Read Again", "Erneut einlesen"), InputGestureText = T("Ctrl+R", "Strg+R") };
        reread.Click += async (_, _) => await ReadAgainAsync();
        canvas.ContextMenu = new ContextMenu();
        canvas.ContextMenu.Items.Add(coordinates);
        canvas.ContextMenu.Items.Add(reread);
        AddShortcut(Key.G, ShowCoordinates, () => coordinates.IsEnabled);
        AddShortcut(Key.R, async () => await ReadAgainAsync(), () => reread.IsEnabled);
        canvas.Viewport.Margin = new Thickness(0, 8, 0, 0);
        canvas.RegionSelected += SetSelection;
        left.Children.Add(canvas.Viewport);

        var footer = new StackPanel();
        KeyboardNavigation.SetTabIndex(footer, 1);
        KeyboardNavigation.SetTabNavigation(footer, KeyboardNavigationMode.Local);
        DockPanel.SetDock(footer, Dock.Bottom);
        right.Children.Add(footer);
        footer.Children.Add(DialogAppearance.Divider());
        jobStatus = Text("", Appearance.SecondaryKey, 11);
        AutomationProperties.SetAutomationId(jobStatus, "receiptEditorStatus");
        AutomationProperties.SetLiveSetting(jobStatus, AutomationLiveSetting.Polite);
        jobStatus.Margin = new Thickness(16, 6, 16, 0);
        footer.Children.Add(jobStatus);
        previewJson = Button(T("Preview JSON", "JSON-Vorschau"), PreviewJson, "receiptPreviewJson",
            T("Shows the extracted values and whether they need review.", "Zeigt die ausgelesenen Werte und ihren Prüfstatus."));
        exportJson = AsyncButton(T("Export JSON…", "JSON exportieren…"), ExportAsync, "receiptExportJson",
            T("Saves the values and review status, including corrections for this receipt.",
                "Speichert Werte und Prüfstatus einschließlich der Korrekturen für diesen Beleg."));
        cancelJob = Button(T("Cancel Operation", "Vorgang abbrechen"), CancelCurrent, "receiptCancelOperation");
        var footerActions = new DockPanel { Margin = new Thickness(16), LastChildFill = false };
        DockPanel.SetDock(previewJson, Dock.Left);
        DockPanel.SetDock(exportJson, Dock.Right);
        DockPanel.SetDock(cancelJob, Dock.Right);
        cancelJob.Margin = new Thickness(0, 0, 6, 0);
        footerActions.Children.Add(previewJson);
        footerActions.Children.Add(exportJson);
        footerActions.Children.Add(cancelJob);
        footer.Children.Add(footerActions);

        var groups = new StackPanel { Margin = new Thickness(16) };
        var maskScroll = new ScrollViewer
        {
            Content = groups, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, Focusable = false,
        };
        KeyboardNavigation.SetTabIndex(maskScroll, 0);
        KeyboardNavigation.SetTabNavigation(maskScroll, KeyboardNavigationMode.Local);
        right.Children.Add(maskScroll);
        var maskPanel = new StackPanel { Margin = new Thickness(0, 5, 0, 0) };
        partner = Entry(mask.Partner, T("Partner", "Partner"), "receiptPartner");
        documentType = Entry(mask.DocumentType, T("Document Type", "Belegart"), "receiptDocumentType");
        Add(maskPanel, MaskEntry(T("Partner", "Partner"), partner,
            T("Name of the business partner whose receipts use this mask.", "Name des Geschäftspartners, für dessen Belege die Maske gilt.")));
        Add(maskPanel, MaskEntry(T("Document Type", "Belegart"), documentType,
            T("Receipt category, such as invoice or delivery note.", "Belegart, etwa Rechnung oder Lieferschein.")), 10);
        maskName = Text("", Appearance.SecondaryKey, 11);
        Add(maskPanel, maskName, 4);
        loadMask = AsyncButton(T("Load Mask…", "Maske laden…"), ChooseMaskAsync, "receiptLoadMask",
            T("Opens a saved JSON mask and evaluates it on this receipt.", "Öffnet eine gespeicherte JSON-Maske und wertet sie am Beleg aus."));
        reloadMask = AsyncButton(T("Reload Mask", "Maske neu laden"), ReloadMaskAsync, "receiptReloadMask",
            T("Reloads the saved mask, discarding unsaved changes.", "Lädt die gespeicherte Maske und verwirft Änderungen."));
        saveMask = AsyncButton(T("Save Mask…", "Maske speichern…"), SaveMaskAsync, "receiptSaveMask",
            T("Saves the rules in a reusable extraction mask.", "Speichert die Regeln als wiederverwendbare Maske."));
        var maskActions = new DockPanel { LastChildFill = false };
        DockPanel.SetDock(saveMask, Dock.Right);
        maskActions.Children.Add(saveMask);
        maskActions.Children.Add(Row(loadMask, reloadMask));
        Add(maskPanel, maskActions, 8);
        suggestMask = AsyncButton(T("Suggest Saved Mask…", "Maske vorschlagen…"), SuggestMaskAsync, "receiptSuggestMask",
            T("Compares this PDF with selected saved JSON masks.",
                "Vergleicht dieses PDF mit ausgewählten gespeicherten JSON-Masken."));
        suggestMask.HorizontalAlignment = HorizontalAlignment.Left;
        Add(maskPanel, suggestMask, 6);
        maskSuggestionStatus = Text("", Appearance.SecondaryKey, 11);
        AutomationProperties.SetLiveSetting(maskSuggestionStatus, AutomationLiveSetting.Polite);
        AutomationProperties.SetAutomationId(maskSuggestionStatus, "receiptMaskSuggestionStatus");
        Status(maskSuggestionStatus, "");
        Add(maskPanel, maskSuggestionStatus, 4);
        Add(groups, Group(T("Extraction Mask", "Maske"), maskPanel));
        selectionGroup = Group(T("Selected Region", "Markierter Bereich"), selectionPanel);
        Add(groups, selectionGroup, 16);
        suggestionsGroup = Group(T("Suggested Fields", "Feldvorschläge"), suggestionsPanel);
        Add(groups, suggestionsGroup, 16);
        var fieldReview = new StackPanel();
        var onlyReview = new CheckBox { Content = T("Show fields that need review", "Nur Felder mit Prüfbedarf anzeigen") };
        onlyReview.SetResourceReference(StyleProperty, "PmtCheck");
        AutomationProperties.SetAutomationId(onlyReview, "receiptReviewOnly");
        onlyReview.Checked += (_, _) => { reviewOnly = true; RenderFields(); };
        onlyReview.Unchecked += (_, _) => { reviewOnly = false; RenderFields(); };
        Add(fieldReview, onlyReview);
        Add(fieldReview, fieldsPanel, 6);
        Add(groups, Group(T("Fields and Current Results", "Felder und aktuelles Ergebnis"), fieldReview), 16);
        invoicePanel.Visibility = Visibility.Collapsed;
        Add(groups, invoicePanel, 16);

        partner.TextChanged += (_, _) =>
        {
            if (!applyingMask)
            {
                mask = mask with { Partner = partner.Text };
                Changed();
            }
        };
        documentType.TextChanged += (_, _) =>
        {
            if (!applyingMask)
            {
                mask = mask with { DocumentType = documentType.Text };
                Changed();
            }
        };
        debounce.Tick += async (_, _) => { debounce.Stop(); await EvaluateAsync(); };
        Loaded += async (_, _) => await ReadPageAsync(inspect: true);
        Closing += (_, e) =>
        {
            if (active == null)
                return;
            e.Cancel = true;
            closing = true;
            CancelCurrent();
        };
        Closed += (_, _) => debounce.Stop();
        RenderFields();
        RenderSuggestions();
        RenderSelection();
        UpdateControls();
    }

    private async Task RunAsync(string notice, Func<CancellationToken, Task> work)
    {
        active?.Cancel();
        var cancellation = new CancellationTokenSource();
        active = cancellation;
        UpdateControls();
        Status(jobStatus, notice);
        bool hasLock = false;
        try
        {
            await jobGate.WaitAsync(cancellation.Token);
            hasLock = true;
            await work(cancellation.Token);
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            if (active == cancellation)
                Status(jobStatus, T("Operation cancelled.", "Vorgang abgebrochen."));
        }
        catch (Exception error) when (OperationError(error))
        {
            if (active == cancellation)
                Status(jobStatus, error.Message);
        }
        finally
        {
            if (hasLock)
                jobGate.Release();
            if (active == cancellation)
            {
                active = null;
                if (closing)
                    Close();
                else
                    UpdateControls();
            }
            cancellation.Dispose();
        }
    }

    private void CancelCurrent()
    {
        debounce.Stop();
        if (active is not { IsCancellationRequested: false } cancellation)
            return;
        cancellation.Cancel();
        Status(jobStatus, T("Cancelling…", "Wird abgebrochen…"));
        UpdateControls();
    }

    private void UpdateControls()
    {
        bool idle = active == null;
        sourceTitle.Text = Path.GetFileName(SourcePath);
        sourceTitle.ToolTip = SourcePath;
        previousPage.IsEnabled = pageIndex > 0;
        nextPage.IsEnabled = pageIndex + 1 < pages.Length;
        previousDocument.IsEnabled = documentIndex > 0;
        nextDocument.IsEnabled = documentIndex + 1 < documents.Count;
        documentPosition.Text = T($"PDF {documentIndex + 1} of {documents.Count}", $"PDF {documentIndex + 1} von {documents.Count}");
        documentNavigation.Visibility = documents.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        pagePosition.Text = T($"Page {pageIndex + 1} of {pages.Length}", $"Seite {pageIndex + 1} von {pages.Length}");
        pageNavigation.Visibility = pages.Length > 1 ? Visibility.Visible : Visibility.Collapsed;
        maskName.Text = maskPath == null ? "" : Path.GetFileName(maskPath);
        maskName.Visibility = maskPath == null ? Visibility.Collapsed : Visibility.Visible;
        coordinates.IsEnabled = pageReady && idle;
        reread.IsEnabled = idle;
        retryPreview.Visibility = !pageReady && idle ? Visibility.Visible : Visibility.Collapsed;
        loadMask.IsEnabled = idle;
        suggestMask.IsEnabled = idle && pageReady && Identity != null;
        compareDocuments.Visibility = documents.Count > 1 ? Visibility.Visible : Visibility.Collapsed;
        compareDocuments.IsEnabled = idle && documents.Count > 1 && mask.Fields.Count > 0;
        reloadMask.IsEnabled = idle && maskPath != null;
        saveMask.IsEnabled = idle && mask.Fields.Count > 0;
        previewJson.IsEnabled = result.ValueKind == JsonValueKind.Object;
        exportJson.IsEnabled = idle && result.ValueKind == JsonValueKind.Object && mask.Fields.Count > 0;
        cancelJob.Visibility = idle ? Visibility.Collapsed : Visibility.Visible;
        cancelJob.IsEnabled = active is { IsCancellationRequested: false };
    }

    private async Task AddTestDocumentsAsync()
    {
        var picker = new OpenFileDialog
        {
            Filter = "PDF|*.pdf", Multiselect = true, Title = T("Choose Test PDFs", "Test-PDFs auswählen"),
        };
        if (picker.ShowDialog(this) != true)
            return;
        int first = documents.Count;
        var seen = documents.ToHashSet(StringComparer.OrdinalIgnoreCase);
        var added = picker.FileNames.Where(seen.Add).ToArray();
        if (documents.Count + added.Length > MaximumComparisonInputs)
        {
            Status(jobStatus, T("Select at most 50 test PDFs.", "Wähle höchstens 50 Prüf-PDFs aus."));
            return;
        }
        documents.AddRange(added);
        if (documents.Count > first)
            await VisitDocumentAsync(first);
    }

    private async Task VisitDocumentAsync(int index)
    {
        if (index < 0 || index >= documents.Count || index == documentIndex)
            return;
        documentIndex = index;
        Status(maskSuggestionStatus, "");
        pageIndex = 0;
        pages = [];
        suggestions = [];
        suggestedValues = [];
        marks = [];
        ClearValues();
        await ReadPageAsync(inspect: true);
    }

    private async Task VisitPageAsync(int index)
    {
        if (index < 0 || index >= pages.Length || index == pageIndex)
            return;
        pageIndex = index;
        await ReadPageAsync(inspect: false);
    }

    private async Task ReadAgainAsync()
    {
        ClearValues();
        await ReadPageAsync(inspect: true, acceptChangedSource: true);
    }

    private async Task ReadPageAsync(bool inspect, bool acceptChangedSource = false)
    {
        debounce.Stop();
        pageReady = false;
        selection = null;
        canvas.Clear();
        RenderSelection();
        string source = SourcePath;
        int page = pageIndex;
        int readRevision = revision;
        var previousIdentity = Identity;
        var snapshot = MaskSnapshot();
        var edits = CurrentCorrections();
        var chosen = CurrentCandidateSelections();
        Status(sourceStatus, T("Reading PDF…", "PDF wird gelesen…"));
        await RunAsync(T("Reading PDF…", "PDF wird gelesen…"), async cancellation =>
        {
            var response = await Client.RequestAsync(inspect ? "inspect" : "previewPage", source, page: page,
                sourceIdentity: acceptChangedSource ? null : previousIdentity, mask: inspect ? snapshot : null,
                corrections: inspect && !acceptChangedSource ? edits : null, cancellationToken: cancellation,
                candidateSelections: inspect && !acceptChangedSource ? chosen : null);
            var identity = inspect ? ReceiptClient.Decode<ReceiptIdentity>(response.Field("sourceIdentity")) : previousIdentity;
            var geometry = inspect ? ReceiptClient.Decode<ReceiptPage[]>(response.Field("pages")) : pages;
            if (identity is not { IsValid: true } || geometry == null || page >= geometry.Length || geometry.Length > 1000
                || geometry.Any(item => !item.IsValid))
                throw new InvalidDataException(T("Invalid receipt page geometry or identity.", "Ungültige Seitengeometrie oder Belegidentität."));
            var raster = await Task.Run(() => ReceiptClient.DecodePreview(response.Field("preview"), page, geometry.Length, identity),
                cancellation);
            cancellation.ThrowIfCancellationRequested();
            pages = geometry;
            if (identities.TryGetValue(source, out var stored) && stored != identity)
            {
                corrections.Remove(source);
                candidateSelections.Remove(source);
            }
            identities[source] = identity;
            canvas.Present(raster, geometry[page], response.Array("words")
                .Select(word => ReceiptClient.Decode<ReceiptRectangle>(word.Field("rectangle")))
                .Where(rectangle => rectangle.IsValid).ToArray());
            pageReady = true;
            if (inspect)
            {
                suggestions = ReceiptClient.Decode<ReceiptField[]>(response.Field("suggestions")) ?? [];
                suggestedValues = ReceiptClient.Decode<ReceiptValue[]>(response.Field("suggestedValues")) ?? [];
                RenderSuggestions();
                if (readRevision == revision && SameMask(snapshot, mask)
                    && !(acceptChangedSource && identity == previousIdentity && (edits.Count > 0 || chosen.Count > 0)))
                    ApplyEvaluation(response, snapshot);
                else
                    Changed();
            }
            else
            {
                if (mask.Fields.Count > 0 && result.ValueKind != JsonValueKind.Object)
                    Changed();
                else
                    Status(jobStatus, "");
            }
            RenderSelection();
            if (marks.FirstOrDefault(evidence => evidence.Page == page) is { } mark)
            {
                canvas.UpdateLayout();
                canvas.Reveal(mark.Rectangle);
            }
            Status(sourceStatus, response.IsTrue("wordsTruncated")
                ? T("The first 10,000 words are clickable. Drag a rectangle to select later words.",
                    "Die ersten 10.000 Wörter sind anklickbar. Ziehe einen Bereich für weitere Wörter auf.")
                : T("Click a word or drag a rectangle to select a region.", "Klicke auf ein Wort oder ziehe einen Rahmen auf."));
        });
        if (!pageReady && SourcePath == source && pageIndex == page && active == null)
            Status(sourceStatus, T("The page preview is unavailable.", "Die Seitenvorschau ist nicht verfügbar."));
    }

    private ReceiptMask MaskSnapshot() => mask with { Fields = [.. mask.Fields] };

    private void AddShortcut(Key key, Action action, Func<bool> enabled)
    {
        var command = new RoutedCommand();
        InputBindings.Add(new KeyBinding(command, key, ModifierKeys.Control));
        CommandBindings.Add(new CommandBinding(command, (_, _) => action(), (_, e) => e.CanExecute = enabled()));
    }

    private Button ZoomButton(bool inward, Action action)
    {
        var title = inward ? T("Zoom In", "Vergrößern") : T("Zoom Out", "Verkleinern");
        var button = Button(title, action, inward ? "receiptZoomIn" : "receiptZoomOut", title);
        AutomationProperties.SetName(button, title);
        button.Width = 32;
        button.Padding = new Thickness(0);
        button.Content = new System.Windows.Shapes.Path
        {
            Data = Geometry.Parse("M 10,6 A 4,4 0 1 1 2,6 A 4,4 0 1 1 10,6 M 9,9 L 13,13 M 4,6 L 8,6"
                + (inward ? " M 6,4 L 6,8" : "")),
            Stroke = Foreground, StrokeThickness = 1.15, StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round, Width = 14, Height = 14, Stretch = Stretch.Uniform,
        };
        return button;
    }

    private static FrameworkElement MaskEntry(string title, TextBox input, string help)
    {
        var row = new DockPanel();
        var label = new Label
        {
            Content = title, Target = input, FontSize = 13, Padding = new Thickness(0, 0, 8, 0),
            VerticalAlignment = VerticalAlignment.Center,
        };
        DockPanel.SetDock(label, Dock.Left);
        row.Children.Add(label);
        AutomationProperties.SetLabeledBy(input, label);
        AutomationProperties.SetHelpText(input, help);
        input.ToolTip = help;
        input.MinHeight = input.Height = 21;
        input.Padding = new Thickness(3, 0, 3, 0);
        input.BorderBrush = DialogAppearance.Border;
        input.Background = DialogAppearance.Field;
        var stacked = new Grid();
        stacked.Children.Add(input);
        var placeholder = Text(title, Appearance.SecondaryKey);
        placeholder.IsHitTestVisible = false;
        placeholder.Margin = new Thickness(4, 0, 3, 0);
        stacked.Children.Add(placeholder);
        void ReflectText() => placeholder.Visibility = input.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        input.TextChanged += (_, _) => ReflectText();
        ReflectText();
        row.Children.Add(stacked);
        return row;
    }

    private static bool SameMask(ReceiptMask left, ReceiptMask right) => left.Version == right.Version
        && left.Partner == right.Partner && left.DocumentType == right.DocumentType && left.Fields.SequenceEqual(right.Fields);

    private Dictionary<string, string> CurrentCorrections() => Identity != null && corrections.TryGetValue(SourcePath, out var edits)
        ? new Dictionary<string, string>(edits, StringComparer.OrdinalIgnoreCase) : new(StringComparer.OrdinalIgnoreCase);

    private Dictionary<string, int> CurrentCandidateSelections() =>
        Identity != null && candidateSelections.TryGetValue(SourcePath, out var selections)
            ? new Dictionary<string, int>(selections, StringComparer.OrdinalIgnoreCase) : new(StringComparer.OrdinalIgnoreCase);

    private void Changed()
    {
        revision++;
        ClearValues();
        UpdateControls();
        if (pageReady && mask.Fields.Count > 0)
        {
            debounce.Stop();
            debounce.Start();
            Status(jobStatus, T("Evaluation pending…", "Auswertung steht aus…"));
        }
    }

    private void ClearValues()
    {
        result = default;
        values = new Dictionary<string, ReceiptValue>(StringComparer.OrdinalIgnoreCase);
        RenderValues();
        RenderInvoice();
    }

    private async Task EvaluateAsync()
    {
        if (!pageReady || Identity is not { } identity || mask.Fields.Count == 0)
            return;
        string source = SourcePath;
        int evaluationRevision = revision;
        var snapshot = MaskSnapshot();
        var edits = CurrentCorrections();
        var chosen = CurrentCandidateSelections();
        await RunAsync(T("Evaluating fields…", "Felder werden ausgewertet…"), async cancellation =>
        {
            var response = await Client.RequestAsync("evaluate", source, sourceIdentity: identity, mask: snapshot,
                corrections: edits, cancellationToken: cancellation, candidateSelections: chosen);
            if (ReceiptClient.Decode<ReceiptIdentity>(response.Field("sourceIdentity")) != identity)
                throw new InvalidDataException(T("The receipt has changed. Read the PDF again.", "Der Beleg wurde geändert. Lies das PDF erneut."));
            if (evaluationRevision == revision && SameMask(snapshot, mask))
                ApplyEvaluation(response, snapshot);
        });
    }

    private void ApplyEvaluation(JsonElement response, ReceiptMask snapshot)
    {
        result = response.Field("result");
        values = ReceiptClient.Values(response, snapshot);
        Status(jobStatus, response.String("evaluationError")
            ?? (result.IsTrue("needsReview") ? T("Review required", "Prüfung erforderlich") : ""));
        if (reviewOnly)
            RenderFields();
        else
            RenderValues();
        RenderInvoice();
    }

    private async Task ChooseMaskAsync()
    {
        var picker = new OpenFileDialog { Filter = "JSON|*.json", Title = T("Choose Extraction Mask", "Extraktionsmaske auswählen") };
        if (picker.ShowDialog(this) == true)
            await LoadMaskAsync(picker.FileName);
    }

    private async Task ReloadMaskAsync()
    {
        if (maskPath != null && MessageBox.Show(this, T("Reload the saved mask and discard unsaved changes?",
            "Gespeicherte Maske neu laden und ungespeicherte Änderungen verwerfen?"), Title, MessageBoxButton.YesNo,
            MessageBoxImage.Question) == MessageBoxResult.Yes)
            await LoadMaskAsync(maskPath);
    }

    private async Task LoadMaskAsync(string path)
    {
        debounce.Stop();
        await RunAsync(T("Loading mask…", "Maske wird geladen…"), async cancellation =>
        {
            var response = await Client.RequestAsync("loadMask", path: path, cancellationToken: cancellation);
            var loaded = ReceiptClient.Decode<ReceiptMask>(response.Field("mask"))
                ?? throw new InvalidDataException(T("The mask could not be read.", "Die Maske konnte nicht gelesen werden."));
            ApplyLoadedMask(loaded, path);
            if (!pageReady)
                Status(jobStatus, T("Mask loaded.", "Maske geladen."));
        });
    }

    private void ApplyLoadedMask(ReceiptMask loaded, string path)
    {
        mask = loaded;
        maskPath = path;
        Status(maskSuggestionStatus, "");
        corrections.Clear();
        candidateSelections.Clear();
        rejected.Clear();
        applyingMask = true;
        partner.Text = mask.Partner;
        documentType.Text = mask.DocumentType;
        applyingMask = false;
        RenderFields();
        RenderSuggestions();
        Changed();
    }

    private async Task SaveMaskAsync()
    {
        string? path = SavePath(T("Save Extraction Mask", "Extraktionsmaske speichern"),
            maskPath == null ? "receipt-mask.json" : Path.GetFileName(maskPath));
        if (path == null)
            return;
        var snapshot = MaskSnapshot();
        debounce.Stop();
        await RunAsync(T("Saving mask…", "Maske wird gespeichert…"), async cancellation =>
        {
            await Client.RequestAsync("saveMask", path: path, mask: snapshot, cancellationToken: cancellation);
            maskPath = path;
            Status(jobStatus, T("Mask saved.", "Maske gespeichert."));
        });
        if (pageReady && result.ValueKind != JsonValueKind.Object)
            await EvaluateAsync();
    }

    private void PreviewJson()
    {
        if (result.ValueKind != JsonValueKind.Object)
            return;
        var panel = new DockPanel { Margin = new Thickness(20) };
        var dialog = Sheet(T("Preview JSON", "JSON-Vorschau"), 640, 490, panel);
        var done = Button(T("Done", "Fertig"), () => dialog.Close());
        done.IsCancel = true;
        done.HorizontalAlignment = HorizontalAlignment.Right;
        DockPanel.SetDock(done, Dock.Bottom);
        panel.Children.Add(done);
        var json = new TextBox
        {
            Text = JsonSerializer.Serialize(result, new JsonSerializerOptions { WriteIndented = true }),
            IsReadOnly = true, TextWrapping = TextWrapping.NoWrap, FontFamily = Typography.Code,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Margin = new Thickness(0, 0, 0, 10),
        };
        AutomationProperties.SetName(json, T("Extraction result JSON", "JSON des Extraktionsergebnisses"));
        panel.Children.Add(json);
        dialog.ShowDialog();
    }

    private async Task ExportAsync()
    {
        if (Identity is not { } identity || result.ValueKind != JsonValueKind.Object)
            return;
        var name = reviewOutput == null || documentIndex != 0 ? Path.GetFileName(SourcePath) + ".json"
            : Path.GetFileNameWithoutExtension(reviewOutput) + "-reviewed.json";
        string? path = SavePath(T("Export Receipt JSON", "Beleg-JSON exportieren"), name);
        if (path == null)
            return;
        var source = SourcePath;
        var snapshot = MaskSnapshot();
        var edits = CurrentCorrections();
        var chosen = CurrentCandidateSelections();
        await RunAsync(T("Exporting JSON…", "JSON wird exportiert…"), async cancellation =>
        {
            await Client.RequestAsync("export", source, path: path, sourceIdentity: identity, mask: snapshot,
                corrections: edits, cancellationToken: cancellation, candidateSelections: chosen);
            Status(jobStatus, T($"JSON saved at {path}", $"JSON gespeichert unter {path}"));
        });
    }
}
