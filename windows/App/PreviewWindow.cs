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
            : T("Markdown preview", "Markdown-Vorschau"), comparison ? 1080 : 800, comparison ? 760 : 560,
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
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);
    private readonly Window window;
    private readonly Func<string, string, string> t;
    private readonly CliBridge cli;
    private readonly ConversionItem result;
    private readonly string markdown;
    private readonly PreviewLocations locations;
    private readonly CancellationTokenSource lifetime = new();
    private readonly CancellationToken cancellation;
    private readonly TextBox raw, search;
    private readonly TextBlock notice, searchStatus, loading;
    private readonly Button format, rendered, find, previous, next;
    private readonly PreviewBrowser browser;
    private readonly PreviewComparison? comparison;
    private readonly DispatcherTimer searchTimer;
    private PreviewContent? content;
    private PreviewMapping? marked;
    private bool rawMode, assetUnavailable, formattedUnavailable;
    private int searchRevision;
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
        var searchEntry = PreviewAppearance.Entry(search, t("Find in preview", "In der Vorschau suchen"));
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
            FontFamily = new FontFamily("Cascadia Mono, Consolas"), Background = PreviewAppearance.Page,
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
            content = await PreviewData.LoadAsync(cli, result, markdown, t("en", "de"), locations.OutputHash, cancellation);
            cancellation.ThrowIfCancellationRequested();
            raw.Text = content.Text;
            SetNotice();
            browser.View.Visibility = Visibility.Visible;
            await browser.LoadAsync(content);
            cancellation.ThrowIfCancellationRequested();
            loading.Visibility = Visibility.Collapsed;
            rendered.IsEnabled = format.IsEnabled = search.IsEnabled = find.IsEnabled = true;
            comparison?.SetOutputVerified(content.MatchesOutput);
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { }
        catch (Exception error) when (CliBridge.IsOperationError(error) || error is TimeoutException or COMException
            or DllNotFoundException or WebView2RuntimeNotFoundException or FileFormatException)
        {
            if (cancellation.IsCancellationRequested)
                return;
            if (content == null)
                loading.Text = t("The Markdown preview could not be loaded.", "Die Markdown-Vorschau konnte nicht geladen werden.");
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
        rendered.IsEnabled = format.IsEnabled = false;
        search.IsEnabled = find.IsEnabled = true;
        rawMode = true;
        comparison?.SetOutputVerified(content?.MatchesOutput == true);
        UpdateModes();
        browser.View.Visibility = Visibility.Collapsed;
        raw.Visibility = Visibility.Visible;
        SetNotice();
        _ = FindAsync(0);
    }

    private void SetNotice()
    {
        if (content == null)
            return;
        var lines = new List<string>();
        if (content.Limited)
            lines.Add(t("Preview limited. Open Markdown to read the complete file.",
                "Vorschau begrenzt. Die vollständige Datei lässt sich über „Markdown öffnen“ lesen."));
        if (formattedUnavailable)
            lines.Add(t("Formatted view unavailable. Showing Markdown source text.",
                "Formatierte Ansicht nicht verfügbar. Markdown-Quelltext wird angezeigt."));
        if (assetUnavailable)
            lines.Add(t("Some local pictures could not be verified or displayed.",
                "Einige lokale Bilder konnten nicht geprüft oder angezeigt werden."));
        if (comparison != null && !content.MatchesOutput)
            lines.Add(t("Result position unavailable because the output could not be verified.",
                "Die Ergebnisposition ist ohne bestätigten Dateistand nicht verfügbar."));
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
        if (rawMode == showRaw)
            return;
        rawMode = showRaw;
        raw.Visibility = rawMode ? Visibility.Visible : Visibility.Collapsed;
        browser.View.Visibility = rawMode ? Visibility.Collapsed : Visibility.Visible;
        UpdateModes();
        if (marked != null && search.Text.Length == 0)
            _ = JumpAsync(marked);
        else
            _ = FindAsync(0);
    }

    private void UpdateModes()
    {
        rendered.Background = rawMode ? PreviewAppearance.ModeTrack : PreviewAppearance.ModeSelection;
        format.Background = rawMode ? PreviewAppearance.ModeSelection : PreviewAppearance.ModeTrack;
        rendered.FontWeight = rawMode ? FontWeights.Normal : FontWeights.SemiBold;
        format.FontWeight = rawMode ? FontWeights.SemiBold : FontWeights.Normal;
    }

    private async Task FindAsync(int direction)
    {
        searchTimer.Stop();
        if (content == null || !search.IsEnabled || cancellation.IsCancellationRequested)
            return;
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
    }

    private async Task<bool> JumpAsync(PreviewMapping mapping)
    {
        if (content is not { MatchesOutput: true } current || cancellation.IsCancellationRequested)
            return false;
        marked = mapping;
        if (rawMode)
        {
            var bytes = Encoding.UTF8.GetBytes(current.Text);
            if (mapping.Offset >= bytes.Length)
                return false;
            try
            {
                int start = StrictUtf8.GetCharCount(bytes.AsSpan(0, mapping.Offset));
                int end = (int)Math.Min(bytes.Length, (long)mapping.Offset + mapping.Length);
                int length = StrictUtf8.GetCharCount(bytes.AsSpan(mapping.Offset, end - mapping.Offset));
                SelectRaw(start, length);
                return true;
            }
            catch (DecoderFallbackException) { return false; }
        }
        var anchor = current.Anchors.Where(a => a.Offset <= mapping.Offset && a.Offset + a.Length > mapping.Offset)
            .MinBy(a => a.Length) ?? current.Anchors.FirstOrDefault(a => a.Offset >= mapping.Offset
                && a.Offset < (long)mapping.Offset + mapping.Length);
        return await MarkAsync(anchor?.Id);
    }

    private void ClearMark()
    {
        if (marked == null)
            return;
        marked = null;
        if (rawMode)
            raw.Select(raw.CaretIndex, 0);
        _ = MarkAsync(null);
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
