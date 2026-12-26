using System.IO;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace PoorMansText;

internal sealed partial class PreviewComparison : IDisposable
{
    private readonly ConversionItem result;
    private readonly PreviewLocations locations;
    private readonly CliBridge cli;
    private readonly Func<string, string, string> t;
    private readonly CancellationToken lifetime;
    private readonly Func<PreviewMapping, Task<bool>> jump;
    private readonly Action clearMark;
    private readonly string? rasterKind;
    private readonly string? hash;
    private readonly long byteCount;
    private readonly TextBlock sourceState, sourceIndicator, rasterState, positionState, number, diagnosticSummary, diagnosticEmpty;
    private readonly ComboBox sections, diagnosticKinds;
    private readonly TextBox cell, locationFilter, diagnosticDetails;
    private readonly ListBox diagnostics;
    private readonly Button recheck, previous, next, fit, zoomOut, zoomIn, rotateLeft, rotateRight;
    private readonly ScrollViewer viewport;
    private readonly Image image = new() { Stretch = Stretch.Fill };
    private readonly Border paper = new() { Background = Brushes.White };
    private readonly List<FileSystemWatcher> watchers = [];
    private CancellationTokenSource? verification, rasterWork;
    private PreviewDiagnostic[] rasterDiagnostics = [];
    private int sourceRevision, positionRevision, verifiedRevision = -1;
    private int index = 1, total, rotation;
    private double? zoom;
    private bool disposing, selecting, outputVerified;
    private bool Verified => verifiedRevision == Volatile.Read(ref sourceRevision);

    internal DockPanel View { get; } = new() { LastChildFill = true };

    internal PreviewComparison(ConversionItem result, PreviewLocations locations, CliBridge cli,
        Func<string, string, string> t, CancellationToken lifetime, Func<PreviewMapping, Task<bool>> jump,
        Action clearMark, UIElement resultView)
    {
        this.result = result;
        this.locations = locations;
        this.cli = cli;
        this.t = t;
        this.lifetime = lifetime;
        this.jump = jump;
        this.clearMark = clearMark;
        hash = locations.SourceIdentity.String("sha256");
        byteCount = PreviewData.Long(locations.SourceIdentity, "byteCount");
        rasterKind = Path.GetExtension(result.Input).ToLowerInvariant() switch
        {
            ".pdf" => "page",
            ".png" or ".jpg" or ".jpeg" or ".gif" or ".bmp" or ".tif" or ".tiff" or ".webp" or ".heic" or ".heif"
                => "frame",
            _ => null,
        };
        index = locations.Mappings.Select(mapping => rasterKind == "page" ? mapping.Location.Page : mapping.Location.Frame)
            .FirstOrDefault(position => position > 0, 1);

        sourceState = Status();
        sourceIndicator = Status();
        sourceIndicator.Margin = new Thickness(0, 0, 8, 0);
        rasterState = Status();
        positionState = Status();
        positionState.Visibility = Visibility.Collapsed;
        recheck = PreviewAppearance.Button(t("Recheck", "Erneut prüfen"), () => _ = VerifyAsync(), "verifyComparison",
            t("Verify the current source against the conversion", "Aktuelle Quelle mit dem aufgezeichneten Dateistand prüfen"));
        recheck.IsEnabled = hash is { Length: 64 } && byteCount >= 0;
        var verificationRow = new DockPanel { Margin = new Thickness(0, 0, 0, 10) };
        DockPanel.SetDock(recheck, Dock.Right);
        verificationRow.Children.Add(recheck);
        verificationRow.Children.Add(sourceIndicator);
        verificationRow.Children.Add(sourceState);
        DockPanel.SetDock(verificationRow, Dock.Top);
        View.Children.Add(verificationRow);

        var choose = new PreviewSection(PreviewLocation.Read(default), t("Choose a section", "Abschnitt wählen"));
        sections = new ComboBox
        {
            DisplayMemberPath = nameof(PreviewSection.Label), ItemsSource = locations.Sections.Prepend(choose).ToArray(),
            SelectedIndex = 0, MinHeight = 23, Height = 23, Padding = new Thickness(6, 0, 6, 0), IsEnabled = false,
        };
        Name(sections, t("Source section", "Quellabschnitt"), "comparisonSections");
        cell = new TextBox { Width = 120, MaxLength = 12, MinHeight = 23,
            ToolTip = t("Cell address, for example B4", "Zelladresse, zum Beispiel B4") };
        Name(cell, t("Cell address", "Zelladresse"), "comparisonCell");
        var go = PreviewAppearance.Button(t("Go", "Zur Zelle"), () => _ = JumpCellAsync(), "comparisonGoCell");
        go.IsEnabled = false;
        cell.TextChanged += (_, _) => go.IsEnabled = cell.Text.Trim().Length != 0;
        cell.KeyDown += (_, args) =>
        {
            if (args.Key != Key.Enter) return;
            args.Handled = true;
            _ = JumpCellAsync();
        };
        var cellRow = Row(PreviewAppearance.Entry(cell, t("Cell, e.g. A1", "Zelle, z. B. A1")), go);
        cellRow.Margin = new Thickness(8, 0, 0, 0);
        cellRow.Visibility = Visibility.Collapsed;
        sections.SelectionChanged += (_, _) =>
        {
            var location = (sections.SelectedItem as PreviewSection)?.Location;
            cellRow.Visibility = location?.Sheet != null ? Visibility.Visible : Visibility.Collapsed;
            cell.Clear();
            if (!selecting && location is { IsKnown: true })
                _ = NavigateAsync(location);
            else if (!selecting)
            {
                positionRevision++;
                clearMark();
                SetPosition("");
            }
        };
        if (rasterKind == null)
        {
            var navigation = new StackPanel { Margin = new Thickness(0, 0, 0, 8) };
            var guidance = MainWindow.Text(t(
                "Source layout preview is available for PDFs and images. Other formats use recorded result references.",
                "Die Quellansicht ist für PDFs und Bilder verfügbar. Andere Formate nutzen aufgezeichnete Ergebnisbezüge."),
                Appearance.SecondaryKey, 11);
            guidance.Margin = new Thickness(0, 0, 0, 5);
            navigation.Children.Add(guidance);
            var sectionRow = new DockPanel();
            var sectionLabel = MainWindow.Text(t("Result section", "Ergebnisabschnitt"));
            sectionLabel.Margin = new Thickness(0, 0, 8, 0);
            sectionRow.Children.Add(sectionLabel);
            DockPanel.SetDock(cellRow, Dock.Right);
            sectionRow.Children.Add(cellRow);
            sectionRow.Children.Add(sections);
            navigation.Children.Add(sectionRow);
            if (locations.SectionsLimited)
                navigation.Children.Add(MainWindow.Text(t("The first 2,048 sections are shown.",
                    "Die ersten 2.048 Abschnitte werden angezeigt."), Appearance.MutedKey, 11));
            DockPanel.SetDock(navigation, Dock.Top);
            View.Children.Add(navigation);
        }

        var diagnosticPanel = new StackPanel { Margin = new Thickness(0, 9, 0, 0) };
        var diagnosticHeading = MainWindow.Text(t("Diagnostics", "Diagnosen"), weight: FontWeights.SemiBold);
        AutomationProperties.SetHeadingLevel(diagnosticHeading, AutomationHeadingLevel.Level2);
        diagnosticSummary = Status();
        diagnosticKinds = new ComboBox { MinHeight = 23, Height = 23, Width = 150, Padding = new Thickness(6, 0, 6, 0) };
        foreach (var kind in new[] { "", "information", "approximation", "contentLoss" })
        {
            diagnosticKinds.Items.Add(new ComboBoxItem
            {
                Tag = kind, Content = kind.Length == 0 ? t("All meanings", "Alle Bedeutungen") : PreviewDiagnostic.KindLabel(kind, t),
            });
        }
        diagnosticKinds.SelectedIndex = 0;
        Name(diagnosticKinds, t("Diagnostic kind", "Diagnoseart"), "comparisonDiagnosticKind");
        locationFilter = new TextBox { MinHeight = 23, Width = 260, MaxLength = 256,
            ToolTip = t("Filter by displayed location", "Nach angezeigter Fundstelle filtern") };
        Name(locationFilter, t("Filter locations", "Fundstellen filtern"), "comparisonDiagnosticLocation");
        diagnosticPanel.Children.Add(Row(diagnosticHeading, diagnosticSummary, MainWindow.Text(t("Meaning", "Bedeutung")),
            diagnosticKinds, PreviewAppearance.Entry(locationFilter, t("Filter locations", "Fundstellen filtern"))));

        diagnosticEmpty = MainWindow.Text("", Appearance.SecondaryKey, 11);
        diagnosticEmpty.Margin = new Thickness(0, 4, 0, 0);
        diagnosticPanel.Children.Add(diagnosticEmpty);
        diagnostics = new ListBox { Height = 110, ItemTemplate = DiagnosticTemplate(), Margin = new Thickness(0, 4, 0, 0) };
        Name(diagnostics, t("Diagnostics", "Diagnosen"), "comparisonDiagnostics");
        diagnosticDetails = new TextBox
        {
            IsReadOnly = true, TextWrapping = TextWrapping.Wrap, MaxHeight = 70,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Margin = new Thickness(0, 4, 0, 0),
            Visibility = Visibility.Collapsed,
        };
        Name(diagnosticDetails, t("Diagnostic details", "Diagnosedetails"), "comparisonDiagnosticDetails");
        diagnosticPanel.Children.Add(diagnostics);
        diagnosticPanel.Children.Add(diagnosticDetails);
        diagnostics.SelectionChanged += (_, _) =>
        {
            if (diagnostics.SelectedItem is not PreviewDiagnostic diagnostic)
            {
                diagnosticDetails.Clear();
                diagnosticDetails.Visibility = Visibility.Collapsed;
                return;
            }
            diagnosticDetails.Text = $"{diagnostic.Code}{Environment.NewLine}{diagnostic.Message}";
            diagnosticDetails.Visibility = Visibility.Visible;
            _ = NavigateAsync(diagnostic.Location);
        };
        diagnosticKinds.SelectionChanged += (_, _) => FilterDiagnostics();
        locationFilter.TextChanged += (_, _) => FilterDiagnostics();
        DockPanel.SetDock(diagnosticPanel, Dock.Bottom);
        View.Children.Add(diagnosticPanel);

        var resultColumn = new DockPanel();
        DockPanel.SetDock(positionState, Dock.Bottom);
        resultColumn.Children.Add(positionState);
        resultColumn.Children.Add(resultView);

        number = Status();
        number.FontFamily = new FontFamily("Cascadia Mono, Consolas");
        previous = PreviewAppearance.IconButton("\uE76B", rasterKind == "page" ? t("Previous page", "Vorherige Seite")
            : t("Previous frame", "Vorheriger Bildframe"), () => _ = StepAsync(-1), "previousSourceRaster");
        next = PreviewAppearance.IconButton("\uE76C", rasterKind == "page" ? t("Next page", "Nächste Seite")
            : t("Next frame", "Nächster Bildframe"), () => _ = StepAsync(1), "nextSourceRaster");
        fit = PreviewAppearance.Button(t("Fit", "Einpassen"), () => { zoom = null; SizeImage(); }, "fitSourceRaster");
        zoomOut = PreviewAppearance.Button("−", () => ChangeZoom(-1), "zoomOutSourceRaster", t("Zoom out", "Verkleinern"));
        zoomIn = PreviewAppearance.Button("+", () => ChangeZoom(1), "zoomInSourceRaster", t("Zoom in", "Vergrößern"));
        rotateLeft = PreviewAppearance.Button("↶", () => Rotate(-90), "rotateSourceLeft", t("Rotate left", "Nach links drehen"));
        rotateRight = PreviewAppearance.Button("↷", () => Rotate(90), "rotateSourceRight", t("Rotate right", "Nach rechts drehen"));
        AutomationProperties.SetName(zoomOut, t("Zoom out", "Verkleinern"));
        AutomationProperties.SetName(zoomIn, t("Zoom in", "Vergrößern"));
        AutomationProperties.SetName(rotateLeft, t("Rotate left", "Nach links drehen"));
        AutomationProperties.SetName(rotateRight, t("Rotate right", "Nach rechts drehen"));

        paper.Child = image;
        paper.HorizontalAlignment = HorizontalAlignment.Center;
        paper.VerticalAlignment = VerticalAlignment.Center;
        paper.Visibility = Visibility.Collapsed;
        viewport = new ScrollViewer
        {
            Content = paper, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch,
        };
        Name(viewport, t("Source raster", "Gerasterte Quelle"), "comparisonRaster");
        viewport.SizeChanged += (_, _) => SizeImage();
        if (rasterKind == null)
            View.Children.Add(resultColumn);
        else
            View.Children.Add(BuildSplitView(resultColumn));
        UpdateRasterTools();
        FilterDiagnostics();
    }

    private Grid BuildSplitView(UIElement resultView)
    {
        var source = new DockPanel();
        var title = MainWindow.Text(t("Source", "Quelle"), weight: FontWeights.SemiBold);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level2);
        title.Margin = new Thickness(0, 0, 0, 5);
        DockPanel.SetDock(title, Dock.Top);
        source.Children.Add(title);
        var tools = Row(previous, number, next, zoomOut, fit, zoomIn, rotateLeft, rotateRight);
        tools.Margin = new Thickness(0, 0, 0, 7);
        DockPanel.SetDock(tools, Dock.Top);
        source.Children.Add(tools);
        var caption = MainWindow.Text(t("Source links are inactive. Preview detail is limited.",
            "Quelllinks sind inaktiv. Die Detailtiefe der Vorschau ist begrenzt."), Appearance.SecondaryKey, 11);
        caption.Margin = new Thickness(0, 8, 0, 0);
        DockPanel.SetDock(caption, Dock.Bottom);
        source.Children.Add(caption);
        var canvas = new Grid();
        canvas.Children.Add(viewport);
        rasterState.HorizontalAlignment = HorizontalAlignment.Center;
        rasterState.TextAlignment = TextAlignment.Center;
        rasterState.IsHitTestVisible = false;
        rasterState.Margin = new Thickness(12);
        canvas.Children.Add(rasterState);
        source.Children.Add(PreviewAppearance.Surface(canvas));

        var panes = new Grid();
        panes.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 220 });
        panes.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(10) });
        panes.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2, GridUnitType.Star), MinWidth = 360 });
        panes.Children.Add(source);
        var splitter = new GridSplitter { Width = 6, HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Stretch, ResizeDirection = GridResizeDirection.Columns,
            Background = PreviewAppearance.Frame };
        AutomationProperties.SetName(splitter, t("Resize source and result", "Breite von Quelle und Ergebnis ändern"));
        Grid.SetColumn(splitter, 1);
        panes.Children.Add(splitter);
        Grid.SetColumn(resultView, 2);
        panes.Children.Add(resultView);
        return panes;
    }

    private static DataTemplate DiagnosticTemplate()
    {
        var stack = new FrameworkElementFactory(typeof(StackPanel));
        var title = new FrameworkElementFactory(typeof(TextBlock));
        title.SetBinding(TextBlock.TextProperty, new Binding(nameof(PreviewDiagnostic.Label)));
        title.SetValue(TextBlock.FontSizeProperty, 11.0);
        title.SetResourceReference(TextBlock.ForegroundProperty, Appearance.SecondaryKey);
        stack.AppendChild(title);
        var message = new FrameworkElementFactory(typeof(TextBlock));
        message.SetBinding(TextBlock.TextProperty, new Binding(nameof(PreviewDiagnostic.Message)));
        message.SetValue(TextBlock.TextTrimmingProperty, TextTrimming.CharacterEllipsis);
        stack.AppendChild(message);
        return new DataTemplate { VisualTree = stack };
    }

    internal void SetOutputVerified(bool matches)
    {
        outputVerified = matches;
        UpdateSectionControls();
    }

    private void UpdateSectionControls() =>
        sections.IsEnabled = Verified && outputVerified && locations.Sections.Length > 0;

    private void SetPosition(string message)
    {
        positionState.Text = message;
        positionState.Visibility = message.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
    }

    private void SetSourceState(string message, string indicator, bool warning = false)
    {
        sourceState.Text = message;
        sourceIndicator.Text = indicator;
        string color = warning ? Appearance.WarningKey : Appearance.SecondaryKey;
        sourceState.SetResourceReference(TextBlock.ForegroundProperty, color);
        sourceIndicator.SetResourceReference(TextBlock.ForegroundProperty, color);
    }

    private static void Name(DependencyObject target, string name, string id)
    {
        AutomationProperties.SetName(target, name);
        AutomationProperties.SetAutomationId(target, id);
    }

    private static TextBlock Status()
    {
        var label = MainWindow.Text("", Appearance.SecondaryKey, 11);
        label.Margin = new Thickness(0, 2, 0, 2);
        AutomationProperties.SetLiveSetting(label, AutomationLiveSetting.Polite);
        return label;
    }

    private static WrapPanel Row(params FrameworkElement[] children)
    {
        var row = new WrapPanel();
        foreach (var child in children)
        {
            child.Margin = new Thickness(0, 2, 6, 2);
            row.Children.Add(child);
        }
        return row;
    }

    internal void Start() => _ = VerifyAsync();

    private async Task VerifyAsync()
    {
        if (disposing || lifetime.IsCancellationRequested)
            return;
        StopWatching();
        verifiedRevision = -1;
        positionRevision++;
        clearMark();
        ClearRaster();
        SetPosition("");
        UpdateSectionControls();
        if (hash is not { Length: 64 } || byteCount < 0 || !Path.IsPathFullyQualified(result.Input))
        {
            SetSourceState(t("A verified source identity was not recorded.", "Es wurde kein belegter Quelldateistand aufgezeichnet."), "⚠", warning: true);
            return;
        }

        int revision = Interlocked.Increment(ref sourceRevision);
        verification = CancellationTokenSource.CreateLinkedTokenSource(lifetime);
        var token = verification.Token;
        SetSourceState(t("Verifying source…", "Quelle wird geprüft…"), "⋯");
        recheck.IsEnabled = false;
        bool canWatch = WatchSource();
        try
        {
            var response = await PreviewData.VerifySourceAsync(cli, result.Input, locations.SourceIdentity, token);
            if (!IsCurrent(revision, token))
                return;
            if (response.Ok && response.Data.IsTrue("matches") && canWatch)
            {
                verifiedRevision = revision;
                SetSourceState(t("Source bytes match the conversion.", "Die Quellbytes stimmen mit der Konvertierung überein."), "✓");
                UpdateSectionControls();
                if (rasterKind != null)
                    await LoadRasterAsync();
            }
            else
            {
                SetSourceState(response.Data.String("state") switch
                {
                    "missing" => t("The source file is missing.", "Die Quelldatei fehlt."),
                    "changed" => t("The source file has changed.", "Die Quelldatei wurde geändert."),
                    _ => t("The source could not be verified.", "Die Quelle konnte nicht geprüft werden."),
                }, "⚠", warning: true);
            }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception error) when (CliBridge.IsOperationError(error))
        {
            if (IsCurrent(revision, token))
                SetSourceState(t("The source could not be verified.", "Die Quelle konnte nicht geprüft werden."), "⚠", warning: true);
        }
        finally
        {
            if (IsCurrent(revision, token))
                recheck.IsEnabled = true;
        }
    }

    private bool WatchSource()
    {
        var directory = Path.GetDirectoryName(result.Input);
        if (directory == null)
            return false;
        try
        {
            AddWatcher(directory, "*");
            if (Directory.GetParent(directory) is { } parent)
                AddWatcher(parent.FullName, Path.GetFileName(directory));
            return true;
        }
        catch (Exception error) when (error is IOException or ArgumentException or UnauthorizedAccessException
            or System.ComponentModel.Win32Exception)
        {
            foreach (var watcher in watchers)
                watcher.Dispose();
            watchers.Clear();
            return false;
        }
    }

    private void AddWatcher(string directory, string filter)
    {
        var watcher = new FileSystemWatcher(directory, filter)
        {
            NotifyFilter = NotifyFilters.FileName | NotifyFilters.DirectoryName | NotifyFilters.LastWrite
                | NotifyFilters.Size | NotifyFilters.Attributes | NotifyFilters.Security,
        };
        watchers.Add(watcher);
        watcher.Changed += (_, _) => SourceChanged();
        watcher.Created += (_, _) => SourceChanged();
        watcher.Deleted += (_, _) => SourceChanged();
        watcher.Renamed += (_, _) => SourceChanged();
        watcher.Error += (_, _) => SourceChanged();
        watcher.EnableRaisingEvents = true;
    }

    private void SourceChanged()
    {
        int revision = Interlocked.Increment(ref sourceRevision);
        View.Dispatcher.BeginInvoke(new Action(() =>
        {
            if (disposing || revision != Volatile.Read(ref sourceRevision))
                return;
            verifiedRevision = -1;
            positionRevision++;
            clearMark();
            ClearRaster();
            SetPosition("");
            UpdateSectionControls();
            SetSourceState(t("Source or folder changed. Recheck the comparison.",
                "Quelle oder Ordner wurde geändert. Bitte erneut prüfen."), "⚠", warning: true);
            recheck.IsEnabled = true;
            StopWatching();
        }), System.Windows.Threading.DispatcherPriority.Send);
    }

    private bool IsCurrent(int revision, CancellationToken token) =>
        !disposing && !token.IsCancellationRequested && revision == Volatile.Read(ref sourceRevision);

    private void StopWatching()
    {
        verification?.Cancel();
        verification?.Dispose();
        verification = null;
        foreach (var watcher in watchers)
            watcher.Dispose();
        watchers.Clear();
    }

    private void ClearRaster()
    {
        rasterWork?.Cancel();
        rasterWork?.Dispose();
        rasterWork = null;
        total = 0;
        image.Source = null;
        paper.Visibility = Visibility.Collapsed;
        rasterState.Text = "";
        rasterDiagnostics = [];
        UpdateRasterTools();
        FilterDiagnostics();
    }

    private async Task LoadRasterAsync()
    {
        if (!Verified || rasterKind == null || hash == null)
            return;
        int revision = verifiedRevision;
        rasterWork?.Cancel();
        rasterWork?.Dispose();
        rasterWork = CancellationTokenSource.CreateLinkedTokenSource(lifetime);
        var token = rasterWork.Token;
        int requested = index;
        image.Source = null;
        paper.Visibility = Visibility.Collapsed;
        rasterState.Text = t("Loading source image…", "Quellbild wird geladen…");
        UpdateRasterTools();
        try
        {
            var raster = await PreviewData.RasterAsync(cli, result.Input, rasterKind, requested, hash, byteCount, token);
            if (!IsCurrent(revision, token))
                return;
            if (raster == null)
            {
                var response = await PreviewData.VerifySourceAsync(cli, result.Input, locations.SourceIdentity, token);
                if (!IsCurrent(revision, token))
                    return;
                if (!response.Ok || !response.Data.IsTrue("matches"))
                {
                    SourceChanged();
                    return;
                }
                RasterUnavailable();
                return;
            }
            var bitmap = await Task.Run(() => PreviewData.Decode(raster), token);
            if (!IsCurrent(revision, token))
                return;
            total = raster.Count;
            image.Source = bitmap;
            paper.Visibility = Visibility.Visible;
            rasterState.Text = "";
            rasterDiagnostics = PreviewDiagnostic.Read(raster.Diagnostics.AsArray(), t);
            FilterDiagnostics();
            SizeImage();
            viewport.ScrollToHome();
            UpdateRasterTools();
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception error) when (CliBridge.IsOperationError(error) || error is NotSupportedException or FormatException)
        {
            if (IsCurrent(revision, token))
                RasterUnavailable();
        }
    }

    private void RasterUnavailable()
    {
        rasterState.Text = t("No passive image is available for this source position.",
            "Für diese Quellposition ist kein passives Vorschaubild verfügbar.");
        UpdateRasterTools();
    }

    private async Task StepAsync(int direction)
    {
        if (!Verified || total <= 0 || index + direction < 1 || index + direction > total)
            return;
        await NavigateAsync(rasterKind == "page" ? new PreviewLocation(index + direction, null, 0, null, 0, 0, 0, null, null, 0)
            : new PreviewLocation(0, null, 0, null, 0, index + direction, 0, null, null, 0));
    }

    [GeneratedRegex(@"\A[A-Z]{1,6}[1-9][0-9]{0,8}\z", RegexOptions.CultureInvariant)]
    private static partial Regex CellAddress();

    private async Task JumpCellAsync()
    {
        if ((sections.SelectedItem as PreviewSection)?.Location is not { Sheet: not null } section)
            return;
        string address = cell.Text.Trim().ToUpperInvariant();
        if (!CellAddress().IsMatch(address))
        {
            SetPosition(t("Enter a cell address such as B4.", "Eine Zelladresse wie B4 eingeben."));
            return;
        }
        await NavigateAsync(section with { Cell = address });
    }

    private async Task NavigateAsync(PreviewLocation location)
    {
        if (!Verified)
        {
            SetPosition(t("Verify the source to use recorded result positions.",
                "Bitte die Quelle prüfen, um aufgezeichnete Ergebnispositionen zu verwenden."));
            return;
        }
        int revision = verifiedRevision;
        int request = ++positionRevision;
        int requested = rasterKind == "page" ? location.Page : location.Frame;
        Task? loading = null;
        if (rasterKind != null && requested > 0 && requested != index && (total == 0 || requested <= total))
        {
            index = requested;
            loading = LoadRasterAsync();
        }
        int sectionIndex = Array.FindIndex(locations.Sections, section => section.Location == location.Section);
        if (sectionIndex >= 0 && sectionIndex + 1 != sections.SelectedIndex)
        {
            selecting = true;
            sections.SelectedIndex = sectionIndex + 1;
            selecting = false;
        }

        var (mapping, exact) = locations.Target(location);
        bool shown = mapping != null && await jump(mapping);
        if (Verified && IsCurrent(revision, lifetime) && request == positionRevision)
        {
            if (!shown)
                clearMark();
            SetPosition(shown
                ? exact ? "" : t("Showing the recorded section position.", "Die aufgezeichnete Abschnittsposition wird angezeigt.")
                : mapping == null ? t("No recorded result position for this location.", "Für diese Fundstelle ist keine Ergebnisposition aufgezeichnet.")
                : t("The position cannot be shown in this preview.", "Die Position lässt sich in dieser Vorschau nicht anzeigen."));
        }
        if (loading != null)
            await loading;
    }

    private void UpdateRasterTools()
    {
        if (rasterKind == null)
            return;
        bool available = Verified && image.Source != null;
        previous.IsEnabled = Verified && index > 1 && total > 0;
        next.IsEnabled = Verified && index < total;
        fit.IsEnabled = zoomIn.IsEnabled = zoomOut.IsEnabled = rotateLeft.IsEnabled = rotateRight.IsEnabled = available;
        number.Text = Verified && total > 0 ? $"{index} / {total}" : "—";
    }

    private void Rotate(int angle)
    {
        rotation = (rotation + angle + 360) % 360;
        paper.LayoutTransform = new RotateTransform(rotation);
        SizeImage();
    }

    private void ChangeZoom(int direction)
    {
        if (image.Source is not BitmapSource)
            return;
        zoom = Math.Clamp((zoom ?? FitScale()) * Math.Pow(1.25, direction), 0.05, 4);
        SizeImage();
    }

    private double FitScale()
    {
        if (image.Source is not BitmapSource bitmap)
            return 1;
        bool rotated = rotation is 90 or 270;
        double width = rotated ? bitmap.PixelHeight : bitmap.PixelWidth;
        double height = rotated ? bitmap.PixelWidth : bitmap.PixelHeight;
        return Math.Clamp(Math.Min((viewport.ActualWidth - 8) / width, (viewport.ActualHeight - 8) / height), 0.01, 1);
    }

    private void SizeImage()
    {
        if (image.Source is not BitmapSource bitmap)
            return;
        double scale = zoom ?? FitScale();
        paper.Width = bitmap.PixelWidth * scale;
        paper.Height = bitmap.PixelHeight * scale;
    }

    private void FilterDiagnostics()
    {
        var kind = (diagnosticKinds.SelectedItem as ComboBoxItem)?.Tag as string;
        var query = locationFilter.Text.Trim();
        var selected = diagnostics.SelectedItem;
        var list = locations.Diagnostics.Concat(rasterDiagnostics).Where(item =>
            (string.IsNullOrEmpty(kind) || item.Kind == kind)
            && (query.Length == 0 || item.Location.Label(t).Contains(query, StringComparison.CurrentCultureIgnoreCase)))
            .ToArray();
        diagnostics.ItemsSource = list;
        if (selected is PreviewDiagnostic previous && list.Contains(previous))
            diagnostics.SelectedItem = previous;
        int totalDiagnostics = locations.Diagnostics.Length + rasterDiagnostics.Length;
        diagnosticSummary.Text = $"{list.Length} / {totalDiagnostics}";
        diagnostics.Visibility = list.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        diagnosticEmpty.Visibility = list.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        diagnosticEmpty.Text = totalDiagnostics == 0
            ? t("No conversion diagnostics.", "Keine Konvertierungsdiagnosen.")
            : t("No diagnostics match these filters.", "Keine Diagnosen entsprechen diesen Filtern.");
    }

    public void Dispose()
    {
        disposing = true;
        Interlocked.Increment(ref sourceRevision);
        StopWatching();
        rasterWork?.Cancel();
        rasterWork?.Dispose();
    }
}

internal static class PreviewJson
{
    internal static IEnumerable<JsonElement> AsArray(this JsonElement value) =>
        value.ValueKind == JsonValueKind.Array ? value.EnumerateArray() : [];
}
