using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Web.WebView2.Core;

namespace PoorMansText;

public sealed partial class MainWindow
{
    partial void AddResultTools(WrapPanel panel, ConversionItem result, string markdown)
    {
        panel.Children.Add(ActionButton(T("Preview", "Vorschau"), () => ShowPreview(result, markdown, false),
            "showPreview", T("Read or search the converted Markdown", "Umgewandeltes Markdown lesen oder durchsuchen")));
        panel.Children.Add(ActionButton(T("Compare", "Vergleichen"), () => ShowPreview(result, markdown, true),
            "showComparison", T("Review the source and converted result", "Quelle und umgewandeltes Ergebnis prüfen")));
    }

    private void ShowPreview(ConversionItem result, string markdown, bool comparison, Window? owner = null)
    {
        var dialog = Dialog(comparison ? T("Compare source and result", "Quelle und Ergebnis vergleichen")
            : T("Markdown preview", "Markdown-Vorschau"), comparison ? 1080 : 960, comparison ? 760 : 660,
            new Grid());
        dialog.Owner = owner ?? this;
        dialog.MinWidth = comparison ? 720 : 540;
        dialog.MinHeight = 450;
        AutomationProperties.SetAutomationId(dialog, comparison ? "comparisonWindow" : "previewWindow");
        using var session = new PreviewWindow(dialog, T, Cli, result, markdown, comparison);
        dialog.ShowDialog();
    }
}

internal sealed class PreviewWindow : IDisposable
{
    private readonly Window window;
    private readonly Func<string, string, string> t;
    private readonly CliBridge cli;
    private readonly ConversionItem result;
    private readonly string markdown;
    private readonly PreviewLocations locations;
    private readonly CancellationTokenSource lifetime = new();
    private readonly CancellationToken cancellation;
    private readonly TextBox raw, search;
    private readonly TextBlock notice, searchStatus, loading, excerptRange;
    private readonly Button format, rendered, find, previous, next, previousExcerpt, nextExcerpt;
    private readonly StackPanel excerptToolbar;
    private readonly Grid searchEntry;
    private readonly PreviewBrowser browser;
    private readonly PreviewComparison? comparison;
    private readonly DispatcherTimer searchTimer;
    private PreviewContent? content;
    private PreviewSections? sections;
    private PreviewExcerpt? excerpt;
    private PreviewFileVersion fileVersion;
    private PreviewHit? lastHit;
    private PreviewMapping? marked;
    private CancellationTokenSource? activeRead;
    private bool rawMode, preferRawMode, assetUnavailable, formattedUnavailable, changed, partialPosition;
    private string? readError;
    private int searchRevision, markRevision;
    private string rawQuery = "";
    private int rawIndex;
    private List<int> rawMatches = [];

    internal PreviewWindow(Window window, Func<string, string, string> t, CliBridge cli, ConversionItem result,
        string markdown, bool compare)
    {
        this.window = window;
        this.t = t;
        this.cli = cli;
        this.result = result;
        this.markdown = markdown;
        cancellation = lifetime.Token;
        locations = new PreviewLocations(result, markdown, t);
        browser = new PreviewBrowser(cli, cancellation);
        browser.ImageUnavailable += () => { assetUnavailable = true; SetNotice(); };
        browser.BrowserFailed += UseRawFallback;
        AutomationProperties.SetName(browser.View, t("Formatted result", "Formatiertes Ergebnis"));

        window.Background = PreviewAppearance.Chrome;
        var root = new DockPanel { Margin = new Thickness(20) };
        window.Content = root;
        var title = MainWindow.Text(compare ? window.Title : t("Preview", "Vorschau"), weight: FontWeights.SemiBold);
        title.Margin = new Thickness(0, 0, 9, 0);
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        var filename = Path.GetFileName(result.Input);
        var file = MainWindow.Text(string.IsNullOrEmpty(filename) ? Path.GetFileName(markdown) : filename, Appearance.SecondaryKey);
        file.TextWrapping = TextWrapping.NoWrap;
        file.TextTrimming = TextTrimming.CharacterEllipsis;
        var heading = new DockPanel { Margin = new Thickness(0, 0, 0, 12) };
        heading.Children.Add(title);
        heading.Children.Add(file);
        DockPanel.SetDock(heading, Dock.Top);
        root.Children.Add(heading);
        var done = PreviewAppearance.Button(t("Done", "Fertig"), window.Close, "closePreview");
        done.HorizontalAlignment = HorizontalAlignment.Right;
        done.Margin = new Thickness(0, 12, 0, 0);
        DockPanel.SetDock(done, Dock.Bottom);
        root.Children.Add(done);

        var resultPanel = new DockPanel();
        if (compare)
        {
            var resultHeading = MainWindow.Text(t("Result", "Ergebnis"), weight: FontWeights.SemiBold);
            AutomationProperties.SetHeadingLevel(resultHeading, AutomationHeadingLevel.Level2);
            resultHeading.Margin = new Thickness(0, 0, 0, 5);
            DockPanel.SetDock(resultHeading, Dock.Top);
            resultPanel.Children.Add(resultHeading);
        }

        rendered = PreviewAppearance.Button(t("Rendered", "Formatiert"), () => SetMode(false), "renderedPreviewMode");
        format = PreviewAppearance.Button("Markdown", () => SetMode(true), "togglePreviewMode",
            t("Show source text", "Quelltext anzeigen"));
        AutomationProperties.SetName(format, t("Show source text", "Quelltext anzeigen"));
        rendered.IsEnabled = format.IsEnabled = false;
        var modes = new UniformGrid { Rows = 1, Width = 210 };
        modes.Children.Add(rendered);
        modes.Children.Add(format);
        UpdateModes();

        search = new TextBox { Width = 220, MinHeight = 23, MaxLength = 256,
            ToolTip = t("Find in preview (Ctrl+F)", "In der Vorschau suchen (Strg+F)"), IsEnabled = false };
        AutomationProperties.SetName(search, t("Find in preview", "In der Vorschau suchen"));
        AutomationProperties.SetAutomationId(search, "previewSearch");
        find = PreviewAppearance.IconButton("\uE721", t("Find in preview", "In der Vorschau suchen"),
            () => HandleKey(Key.F, ModifierKeys.Control), "focusPreviewSearch");
        find.IsEnabled = false;
        previous = PreviewAppearance.IconButton("\uE70E", t("Find previous match (Shift+F3)", "Vorheriger Treffer (Umschalt+F3)"),
            () => _ = FindAsync(-1), "previousPreviewMatch");
        next = PreviewAppearance.IconButton("\uE70D", t("Find next match (F3)", "Nächster Treffer (F3)"),
            () => _ = FindAsync(1), "nextPreviewMatch");
        previous.IsEnabled = next.IsEnabled = false;

        var searchPanel = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        searchEntry = PreviewAppearance.Entry(search, t("Find in preview", "In der Vorschau suchen"));
        foreach (var control in new FrameworkElement[] { find, searchEntry, previous, next })
        {
            control.Margin = new Thickness(8, 0, 0, 0);
            searchPanel.Children.Add(control);
        }
        var tools = new Grid { Margin = new Thickness(0, 0, 0, 9) };
        tools.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        tools.ColumnDefinitions.Add(new ColumnDefinition());
        tools.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        tools.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        tools.Children.Add(modes);
        tools.Children.Add(searchPanel);
        tools.SizeChanged += (_, args) =>
        {
            double width = args.NewSize.Width;
            bool stacked = width < 470;
            Grid.SetRow(searchPanel, stacked ? 1 : 0);
            Grid.SetColumn(searchPanel, stacked ? 0 : 1);
            Grid.SetColumnSpan(searchPanel, stacked ? 2 : 1);
            searchPanel.Margin = stacked ? new Thickness(0, 6, 0, 0) : new Thickness(0);
            search.Width = Math.Clamp(width - (stacked ? 132 : 342), 125, 220);
        };
        Grid.SetColumn(searchPanel, 1);
        DockPanel.SetDock(tools, Dock.Top);
        resultPanel.Children.Add(tools);

        previousExcerpt = PreviewAppearance.IconButton("\uE76B", t("Previous excerpt", "Vorheriger Ausschnitt"),
            () => _ = TurnAsync(true), "previousPreviewExcerpt");
        nextExcerpt = PreviewAppearance.IconButton("\uE76C", t("Next excerpt", "Nächster Ausschnitt"),
            () => _ = TurnAsync(false), "nextPreviewExcerpt");
        excerptRange = MainWindow.Text("", Appearance.MutedKey, 11);
        AutomationProperties.SetAutomationId(excerptRange, "previewExcerptRange");
        AutomationProperties.SetLiveSetting(excerptRange, AutomationLiveSetting.Polite);
        excerptToolbar = new StackPanel
        {
            Orientation = Orientation.Horizontal, Margin = new Thickness(0, 0, 0, 8),
            Visibility = Visibility.Collapsed,
        };
        foreach (var control in new FrameworkElement[] { previousExcerpt, nextExcerpt, excerptRange })
        {
            control.Margin = new Thickness(0, 0, 8, 0);
            control.VerticalAlignment = VerticalAlignment.Center;
            excerptToolbar.Children.Add(control);
        }
        DockPanel.SetDock(excerptToolbar, Dock.Top);
        resultPanel.Children.Add(excerptToolbar);

        searchStatus = MainWindow.Text("", Appearance.MutedKey, 11);
        AutomationProperties.SetLiveSetting(searchStatus, AutomationLiveSetting.Polite);
        notice = MainWindow.Text(t("Links are inactive in the preview.", "Links sind in der Vorschau nicht aktiv."),
            Appearance.SecondaryKey, 11);
        AutomationProperties.SetLiveSetting(notice, AutomationLiveSetting.Polite);
        searchStatus.Margin = new Thickness(6, 0, 0, 0);
        var footer = new DockPanel { Margin = new Thickness(0, 8, 0, 0) };
        DockPanel.SetDock(searchStatus, Dock.Right);
        footer.Children.Add(searchStatus);
        footer.Children.Add(notice);
        DockPanel.SetDock(footer, Dock.Bottom);
        resultPanel.Children.Add(footer);

        raw = new TextBox
        {
            IsReadOnly = true, AcceptsReturn = true, TextWrapping = TextWrapping.NoWrap,
            FontFamily = Typography.Code, Background = PreviewAppearance.Page,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Padding = new Thickness(12), BorderThickness = new Thickness(0), Visibility = Visibility.Collapsed,
            IsInactiveSelectionHighlightEnabled = true,
        };
        AutomationProperties.SetName(raw, t("Markdown source text", "Markdown-Quelltext"));
        var viewport = new Grid();
        viewport.Children.Add(raw);
        viewport.Children.Add(browser.View);
        var activity = MainWindow.Text(t("Loading preview…", "Vorschau wird geladen…"), Appearance.SecondaryKey);
        activity.HorizontalAlignment = HorizontalAlignment.Center;
        activity.VerticalAlignment = VerticalAlignment.Center;
        viewport.Children.Add(activity);
        loading = activity;
        resultPanel.Children.Add(PreviewAppearance.Surface(viewport));
        if (compare)
        {
            comparison = new PreviewComparison(result, locations, cli, t, cancellation, JumpAsync, ClearMark, resultPanel);
            root.Children.Add(comparison.View);
        }
        else
            root.Children.Add(resultPanel);

        searchTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(160) };
        searchTimer.Tick += async (_, _) => { searchTimer.Stop(); await FindAsync(0); };
        search.TextChanged += (_, _) =>
        {
            searchRevision++;
            searchTimer.Stop();
            if (sections?.IsLong == true)
            {
                activeRead?.Cancel();
                lastHit = null;
                searchStatus.Text = "";
                previous.IsEnabled = next.IsEnabled = search.Text.Length > 0 && !changed;
            }
            else
                searchTimer.Start();
        };
        search.PreviewKeyDown += (_, args) =>
        {
            if (args.Key != Key.Enter)
                return;
            args.Handled = true;
            _ = FindAsync(Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) ? -1 : 1);
        };
        window.PreviewKeyDown += (_, args) =>
        {
            if (args.Handled)
                return;
            var key = args.Key;
            var modifiers = Keyboard.Modifiers;
            if (key == Key.Escape && modifiers == ModifierKeys.None
                || key == Key.F && modifiers == ModifierKeys.Control
                || key == Key.F3 && modifiers is ModifierKeys.None or ModifierKeys.Shift)
            {
                args.Handled = true;
                // Der WebView leitet manche Tastendrücke aus einem synchronen COM-Ereignis weiter.
                window.Dispatcher.BeginInvoke(new Action(() => HandleKey(key, modifiers)));
            }
        };
        window.Loaded += async (_, _) =>
        {
            comparison?.Start();
            await LoadAsync();
        };
    }

    private async Task LoadAsync()
    {
        try
        {
            PreviewContent initial;
            using (var file = await Task.Run(() => PreviewFile.Open(markdown), cancellation))
            {
                fileVersion = PreviewFile.Version(file);
                initial = await PreviewData.LoadAsync(cli, result, markdown, t("en", "de"), locations.OutputHash, cancellation);
                sections = await Task.Run(() => PreviewSections.Read(file, initial.Text,
                    initial.MatchesOutput ? locations.OutputHash : null, cancellation), cancellation);
                if (PreviewFile.Version(file) != fileVersion)
                    throw new PreviewFileChangedException();
            }
            cancellation.ThrowIfCancellationRequested();
            content = initial;
            ShowExcerpt(sections.First);
            SetNotice();
            if (sections.IsLong)
            {
                var label = t("Find in Markdown file", "In der Markdown-Datei suchen");
                AutomationProperties.SetName(search, label);
                search.ToolTip = label + t(" (Enter or F3)", " (Eingabe oder F3)");
                var placeholder = searchEntry.Children.OfType<TextBlock>().FirstOrDefault();
                if (placeholder != null)
                    placeholder.Text = label;
            }
            await browser.LoadAsync(content);
            cancellation.ThrowIfCancellationRequested();
            loading.Visibility = Visibility.Collapsed;
            search.IsEnabled = find.IsEnabled = true;
            UpdateModes();
            comparison?.SetOutputVerified(sections.Verified);
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
        catch (Exception error) when (CliBridge.IsOperationError(error) || error is TimeoutException or COMException
            or DllNotFoundException or WebView2RuntimeNotFoundException or FileFormatException or DecoderFallbackException)
        {
            if (cancellation.IsCancellationRequested)
                return;
            if (content == null)
                loading.Text = error is PreviewFileChangedException
                    ? t("The Markdown file changed. Reopen the preview.", "Die Markdown-Datei wurde geändert. Öffne die Vorschau erneut.")
                    : t("The Markdown preview could not be loaded.", "Die Markdown-Vorschau konnte nicht geladen werden.");
            else
            {
                var code = $"WebView2 {error.GetType().Name} (0x{error.HResult:X8})";
                AutomationProperties.SetHelpText(raw, code);
                raw.ToolTip = code;
                UseRawFallback();
            }
        }
    }

    private void UseRawFallback()
    {
        if (cancellation.IsCancellationRequested)
            return;
        formattedUnavailable = true;
        loading.Visibility = Visibility.Collapsed;
        search.IsEnabled = find.IsEnabled = !changed;
        comparison?.SetOutputVerified(!changed && sections?.Verified == true);
        DisplayMode(true);
        SetNotice();
        _ = FindAsync(0);
    }

    private void SetNotice()
    {
        if (content == null)
            return;
        var lines = new List<string>();
        if (changed)
            lines.Add(t("The Markdown file changed. Reopen the preview.", "Die Markdown-Datei wurde geändert. Öffne die Vorschau erneut."));
        if (readError != null)
            lines.Add(readError);
        if (!rawMode && content.Limited && sections?.IsLong != true)
            lines.Add(t("Rendered preview limited.", "Formatierte Vorschau begrenzt."));
        if (formattedUnavailable)
            lines.Add(t("Formatted view unavailable. Showing Markdown source text.",
                "Formatierte Ansicht nicht verfügbar. Markdown-Quelltext wird angezeigt."));
        if (!rawMode && assetUnavailable)
            lines.Add(t("Some local pictures could not be verified or displayed.",
                "Einige lokale Bilder konnten nicht geprüft oder angezeigt werden."));
        if (comparison != null && !changed && sections?.Verified != true)
            lines.Add(t("Result position unavailable because the output could not be verified.",
                "Die Ergebnisposition ist ohne bestätigten Dateistand nicht verfügbar."));
        if (partialPosition)
            lines.Add(t("Showing the start of this verified position.", "Die Vorschau zeigt den Anfang dieser bestätigten Fundstelle."));
        lines.Add(t("Links are inactive in the preview.", "Links sind in der Vorschau nicht aktiv."));
        notice.Text = string.Join(Environment.NewLine, lines);
    }

    private void HandleKey(Key key, ModifierKeys modifiers)
    {
        if (cancellation.IsCancellationRequested)
            return;
        if (key == Key.Escape)
            window.Close();
        else if (key == Key.F)
        {
            search.Focus();
            search.SelectAll();
        }
        else
            _ = FindAsync(modifiers == ModifierKeys.Shift ? -1 : 1);
    }

    private void SetMode(bool showRaw)
    {
        if (rawMode == showRaw || excerpt != sections?.First || formattedUnavailable)
            return;
        preferRawMode = showRaw;
        if (!showRaw && partialPosition)
            ClearMark();
        DisplayMode(showRaw);
        if (marked != null && search.Text.Length == 0)
            _ = JumpAsync(marked);
        else
            _ = FindAsync(0);
    }

    private void DisplayMode(bool showRaw)
    {
        rawMode = showRaw;
        raw.Visibility = showRaw ? Visibility.Visible : Visibility.Collapsed;
        browser.View.Visibility = showRaw ? Visibility.Collapsed : Visibility.Visible;
        UpdateModes();
        SetNotice();
    }

    private void ShowExcerpt(PreviewExcerpt value, bool forceSource = false)
    {
        excerpt = value;
        raw.Text = value.Text;
        raw.Select(0, 0);
        raw.ScrollToLine(0);
        raw.ScrollToHorizontalOffset(0);
        if (sections is { IsLong: true } file)
        {
            excerptToolbar.Visibility = Visibility.Visible;
            excerptRange.Text = t($"Bytes {value.Offset + 1:N0}–{value.End:N0} of {file.Length:N0}",
                $"Bytes {value.Offset + 1:N0}–{value.End:N0} von {file.Length:N0}");
            previousExcerpt.IsEnabled = !changed && value.Offset > 0;
            nextExcerpt.IsEnabled = !changed && value.End < file.Length;
        }
        DisplayMode(forceSource || formattedUnavailable || preferRawMode || value != sections?.First);
    }

    private void UpdateModes()
    {
        rendered.Background = rawMode ? PreviewAppearance.ModeTrack : PreviewAppearance.ModeSelection;
        format.Background = rawMode ? PreviewAppearance.ModeSelection : PreviewAppearance.ModeTrack;
        rendered.FontWeight = rawMode ? FontWeights.Normal : FontWeights.SemiBold;
        format.FontWeight = rawMode ? FontWeights.SemiBold : FontWeights.Normal;
        rendered.IsEnabled = format.IsEnabled = content != null && excerpt == sections?.First && !formattedUnavailable;
    }

    private async Task TurnAsync(bool earlier)
    {
        if (sections is not { } file || excerpt is not { } current)
            return;
        await ReadAsync((stream, token) => file.Adjacent(stream, current, earlier, token), value =>
        {
            ClearMark();
            lastHit = null;
            searchStatus.Text = "";
            ShowExcerpt(value);
            return true;
        });
    }

    private async Task<bool> ReadAsync<T>(Func<Stream, CancellationToken, T> operation, Func<T, bool> apply)
    {
        if (changed || cancellation.IsCancellationRequested)
            return false;
        activeRead?.Cancel();
        using var request = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        activeRead = request;
        var token = request.Token;
        readError = null;
        SetNotice();
        try
        {
            var value = await Task.Run(() =>
            {
                using var file = PreviewFile.Open(markdown);
                if (PreviewFile.Version(file) != fileVersion)
                    throw new PreviewFileChangedException();
                var result = operation(file, token);
                if (PreviewFile.Version(file) != fileVersion)
                    throw new PreviewFileChangedException();
                return result;
            }, token);
            return !token.IsCancellationRequested && apply(value);
        }
        catch (Exception error) when (error is IOException or InvalidDataException or DecoderFallbackException or OperationCanceledException)
        {
            if (token.IsCancellationRequested)
                return false;
            if (error is IOException)
            {
                changed = true;
                ClearMark();
                search.IsEnabled = find.IsEnabled = previous.IsEnabled = next.IsEnabled = false;
                previousExcerpt.IsEnabled = nextExcerpt.IsEnabled = false;
                comparison?.SetOutputVerified(false);
            }
            else
                readError = t("This Markdown excerpt could not be read as UTF-8.",
                    "Dieser Markdown-Ausschnitt konnte nicht als UTF-8 gelesen werden.");
            SetNotice();
            return false;
        }
        finally
        {
            if (activeRead == request)
                activeRead = null;
        }
    }

    private async Task FindAsync(int direction)
    {
        searchTimer.Stop();
        if (content == null || !search.IsEnabled || cancellation.IsCancellationRequested)
            return;
        if (sections is { IsLong: true } file)
        {
            if (direction == 0 || search.Text.Length == 0 || excerpt is not { } current)
                return;
            string query = search.Text;
            bool earlier = direction < 0;
            long start = earlier ? lastHit?.Start ?? current.End : lastHit?.End ?? current.Offset;
            searchStatus.Text = t("Searching Markdown…", "Markdown wird durchsucht…");
            await ReadAsync((stream, token) => file.Find(stream, query, start, earlier, token), match =>
            {
                searchStatus.Text = match == null ? t("No matches", "Keine Treffer") : "";
                if (match == null)
                    return true;
                ClearMark();
                lastHit = match;
                preferRawMode = true;
                ShowExcerpt(match.Excerpt, forceSource: true);
                if (match.Excerpt.Selection(match.Start, match.End) is { } selection)
                    SelectRaw(selection.Start, selection.Length);
                return true;
            });
            if (searchStatus.Text == t("Searching Markdown…", "Markdown wird durchsucht…") && activeRead == null)
                searchStatus.Text = "";
            return;
        }
        int revision = ++searchRevision;
        try
        {
            int[] position = rawMode ? FindRaw(search.Text, direction) : await browser.FindAsync(search.Text, direction);
            if (revision != searchRevision || cancellation.IsCancellationRequested || position.Length != 2)
                return;
            previous.IsEnabled = next.IsEnabled = position[1] > 0;
            searchStatus.Text = search.Text.Length == 0 ? "" : position[1] == 0
                ? t("No matches", "Keine Treffer")
                : t($"{position[0]} of {position[1]}{(position[1] == 10000 ? "+" : "")}",
                    $"{position[0]} von {position[1]}{(position[1] == 10000 ? "+" : "")}");
        }
        catch (Exception error) when (error is InvalidOperationException or COMException or System.Text.Json.JsonException)
        {
            if (!cancellation.IsCancellationRequested)
                searchStatus.Text = t("Search unavailable", "Suche nicht verfügbar");
        }
    }

    private int[] FindRaw(string query, int direction)
    {
        if (direction == 0 || !string.Equals(rawQuery, query, StringComparison.Ordinal))
        {
            rawQuery = query;
            rawMatches.Clear();
            if (query.Length > 0)
            {
                for (int position = 0; rawMatches.Count < 10_000 && position < raw.Text.Length;)
                {
                    int found = raw.Text.IndexOf(query, position, StringComparison.OrdinalIgnoreCase);
                    if (found < 0)
                        break;
                    rawMatches.Add(found);
                    position = found + query.Length;
                }
            }
            rawIndex = direction < 0 ? rawMatches.Count - 1 : 0;
        }
        else if (rawMatches.Count > 0)
            rawIndex = (rawIndex + direction + rawMatches.Count) % rawMatches.Count;
        if (rawMatches.Count == 0)
        {
            raw.Select(raw.CaretIndex, 0);
            return [0, 0];
        }
        SelectRaw(rawMatches[rawIndex], query.Length);
        return [rawIndex + 1, rawMatches.Count];
    }

    private void SelectRaw(int start, int count)
    {
        raw.Select(start, count);
        int line = raw.GetLineIndexFromCharacterIndex(start);
        if (line >= 0)
            raw.ScrollToLine(line);
        else
            raw.Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(() =>
            {
                if (cancellation.IsCancellationRequested || !rawMode || raw.SelectionStart != start
                    || raw.SelectionLength != count)
                    return;
                int visibleLine = raw.GetLineIndexFromCharacterIndex(start);
                if (visibleLine >= 0)
                    raw.ScrollToLine(visibleLine);
            }));
    }

    private async Task<bool> JumpAsync(PreviewMapping mapping)
    {
        if (sections is not { Verified: true } file || content is not { } current || changed)
            return false;
        long end = (long)mapping.Offset + mapping.Length;
        int revision = ++markRevision;
        string? anchor = null;
        bool selectRaw = false;
        bool located = await ReadAsync((stream, token) => file.Reveal(stream, mapping.Offset, end, token), value =>
        {
            if (revision != markRevision || value?.Selection(mapping.Offset, end, partial: true) is not { } selection)
                return false;
            marked = mapping;
            lastHit = null;
            partialPosition = end > value.End;
            bool forceSource = partialPosition || value != file.First || value.Text.StartsWith('\uFEFF');
            ShowExcerpt(value, forceSource);
            if (rawMode)
            {
                SelectRaw(selection.Start, selection.Length);
                selectRaw = true;
            }
            else
            {
                anchor = (current.Anchors.Where(a => a.Offset <= mapping.Offset && a.Offset + a.Length > mapping.Offset)
                    .MinBy(a => a.Length) ?? current.Anchors.FirstOrDefault(a => a.Offset >= mapping.Offset && a.Offset < end))?.Id;
            }
            return true;
        });
        return located && revision == markRevision && (selectRaw || await MarkAsync(anchor));
    }

    private void ClearMark()
    {
        markRevision++;
        if (marked == null)
            return;
        marked = null;
        partialPosition = false;
        if (rawMode)
            raw.Select(raw.CaretIndex, 0);
        _ = MarkAsync(null);
        SetNotice();
    }

    private async Task<bool> MarkAsync(string? id)
    {
        if (cancellation.IsCancellationRequested)
            return false;
        try { return await browser.MarkAsync(id); }
        catch (Exception error) when (error is InvalidOperationException or COMException) { return false; }
    }

    public void Dispose()
    {
        if (cancellation.IsCancellationRequested)
            return;
        lifetime.Cancel();
        activeRead?.Cancel();
        searchTimer.Stop();
        comparison?.Dispose();
        browser.Dispose();
        lifetime.Dispose();
    }
}

internal static class PreviewAppearance
{
    internal static Brush Chrome => Brush("#ececec", "#323232", SystemColors.ControlBrush);
    internal static Brush Page => Brush("#ffffff", "#1e1e1e", SystemColors.WindowBrush);
    internal static Brush Frame => Brush("#d4d4d4", "#484848", SystemColors.WindowTextBrush);
    internal static Brush ModeTrack => Brush("#dedede", "#393939", SystemColors.ControlBrush);
    internal static Brush ModeSelection => Brush("#fdfdfd", "#646464", SystemColors.WindowBrush);

    internal static Border Surface(UIElement content) =>
        new() { Background = Page, BorderBrush = Frame, BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8), Padding = new Thickness(1), Child = content };

    internal static Button Button(string label, Action action, string id, string? help = null)
    {
        var control = MainWindow.ActionButton(label, action, id, help);
        control.SetResourceReference(FrameworkElement.StyleProperty, "PmtMainAction");
        control.MinHeight = control.Height = 23;
        control.Padding = new Thickness(8, 1, 8, 1);
        return control;
    }

    internal static Button IconButton(string glyph, string name, Action action, string id)
    {
        var control = Button(name, action, id, name);
        control.Content = new TextBlock { Text = glyph, FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets") };
        control.MinWidth = 30;
        AutomationProperties.SetName(control, name);
        return control;
    }

    internal static Grid Entry(TextBox input, string hint, bool compact = false)
    {
        input.Height = 23;
        input.Padding = new Thickness(compact ? 1 : 5, 0, 5, 0);
        input.VerticalContentAlignment = VerticalAlignment.Center;
        var placeholder = MainWindow.Text(hint, compact ? "PmtInputHint" : Appearance.MutedKey);
        placeholder.Margin = new Thickness(compact ? 4 : 8, 0, 4, 0);
        placeholder.TextWrapping = TextWrapping.NoWrap;
        placeholder.TextTrimming = TextTrimming.CharacterEllipsis;
        placeholder.IsHitTestVisible = false;
        var layout = new Grid();
        layout.Children.Add(input);
        layout.Children.Add(placeholder);
        void Update() => placeholder.Visibility = input.Text.Length == 0 && !input.IsKeyboardFocusWithin
            ? Visibility.Visible : Visibility.Collapsed;
        input.TextChanged += (_, _) => Update();
        input.IsKeyboardFocusWithinChanged += (_, _) => Update();
        Update();
        return layout;
    }

    private static Brush Brush(string light, string dark, Brush highContrast)
    {
        if (SystemParameters.HighContrast)
            return highContrast;
        var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(Appearance.IsDark ? dark : light)!);
        brush.Freeze();
        return brush;
    }
}
