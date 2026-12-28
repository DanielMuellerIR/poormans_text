using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Windows;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace PoorMansText;

internal sealed class PreviewBrowser(CliBridge cli, CancellationToken lifetime) : IDisposable
{
    private const int MaximumCachedImageBytes = 64 * 1024 * 1024;
    private const string DocumentPolicy = "default-src 'none'; script-src 'none'; style-src 'unsafe-inline'; "
        + "img-src https://pmt.invalid; font-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";
    private const string FontStylesheet = """
        @font-face { font-family: Geist; src: url(Geist-Regular.otf) format("opentype"); }
        @font-face { font-family: Geist; src: url(Geist-SemiBold.otf) format("opentype"); font-weight: 600 900; }
        @font-face { font-family: "Geist Mono"; src: url(GeistMono-Regular.otf) format("opentype"); }
        @font-face { font-family: "Geist Mono"; src: url(GeistMono-SemiBold.otf) format("opentype"); font-weight: 600 900; }
        body { font-family: Geist, system-ui, sans-serif; }
        pre, code { font-family: "Geist Mono", ui-monospace, monospace; }
        """;
    private static readonly string[] FontFiles =
        ["Geist-Regular.otf", "Geist-SemiBold.otf", "GeistMono-Regular.otf", "GeistMono-SemiBold.otf"];

    private readonly string documentUrl = $"https://pmt.invalid/{Guid.NewGuid():N}/document";
    private readonly SemaphoreSlim imageSlots = new(2);
    private readonly Dictionary<string, Task<PreviewRaster?>> images = new(StringComparer.Ordinal);
    private int cachedImageBytes;
    private bool disposed;

    internal WebView2 View { get; } = new() { Visibility = Visibility.Collapsed, AllowDrop = false };
    internal bool Ready { get; private set; }
    internal event Action? ImageUnavailable;
    internal event Action? BrowserFailed;

    internal async Task LoadAsync(PreviewContent data)
    {
        var userData = Path.Combine(Preferences.SettingsDirectory, "PreviewWebView");
        var options = new CoreWebView2EnvironmentOptions("--disable-background-networking");
        var environment = await CoreWebView2Environment.CreateAsync(userDataFolder: userData, options: options);
        lifetime.ThrowIfCancellationRequested();
        var controller = environment.CreateCoreWebView2ControllerOptions();
        controller.IsInPrivateModeEnabled = true;
        await View.EnsureCoreWebView2Async(environment, controller);
        lifetime.ThrowIfCancellationRequested();

        var core = View.CoreWebView2;
        core.Profile.PreferredColorScheme = Appearance.IsDark
            ? CoreWebView2PreferredColorScheme.Dark : CoreWebView2PreferredColorScheme.Light;
        var settings = core.Settings;
        settings.IsScriptEnabled = false;
        settings.IsWebMessageEnabled = false;
        settings.AreHostObjectsAllowed = false;
        settings.AreDevToolsEnabled = false;
        settings.AreDefaultContextMenusEnabled = false;
        settings.AreDefaultScriptDialogsEnabled = false;
        settings.AreBrowserAcceleratorKeysEnabled = false;
        settings.IsBuiltInErrorPageEnabled = false;
        settings.IsGeneralAutofillEnabled = false;
        settings.IsPasswordAutosaveEnabled = false;
        settings.IsStatusBarEnabled = false;
        settings.IsZoomControlEnabled = false;
        View.AllowExternalDrop = false;

        bool openingDocument = true;
        core.NavigationStarting += (_, args) =>
        {
            // WebView2 kann eine programmgesteuerte Erstnavigation aus dem
            // Klick im Ergebnisfenster als Benutzeraktion kennzeichnen. Nur
            // die einmalige, zufällige lokale Dokumentadresse darf passieren.
            args.Cancel = !openingDocument || args.IsRedirected
                || !string.Equals(args.Uri, documentUrl, StringComparison.Ordinal);
            if (!args.Cancel)
                openingDocument = false;
        };
        core.FrameNavigationStarting += (_, args) => args.Cancel = true;
        core.NewWindowRequested += (_, args) => args.Handled = true;
        core.LaunchingExternalUriScheme += (_, args) => args.Cancel = true;
        core.DownloadStarting += (_, args) => { args.Cancel = true; args.Handled = true; };
        core.PermissionRequested += (_, args) => args.State = CoreWebView2PermissionState.Deny;
        core.ProcessFailed += (_, _) =>
        {
            Ready = false;
            if (!lifetime.IsCancellationRequested)
                BrowserFailed?.Invoke();
        };

        var registered = data.Assets.ToDictionary(asset => asset.Url, StringComparer.Ordinal);
        // WebView2 kann in einem privaten Profil die Systemfarben anstelle
        // der gewählten App-Darstellung verwenden. Nur das vom gemeinsamen
        // Renderer erzeugte Stylesheet ergänzen, Dokumentinhalt nie ändern.
        var markup = data.Html;
        int styleEnd = markup.IndexOf("</style></head>", StringComparison.Ordinal);
        if (styleEnd >= 0)
        {
            markup = markup.Insert(styleEnd, FontStylesheet);
            // Metadaten und HTTP-Header gelten gleichzeitig. Nur die bekannte
            // Schriftregel des Renderers für die lokalen WebView2-Antworten öffnen.
            const string rendererPolicy = "font-src 'none'; connect-src 'none';";
            const string localFonts = "font-src 'self'; connect-src 'none';";
            int fontPolicy = markup.IndexOf(rendererPolicy, StringComparison.Ordinal);
            if (fontPolicy >= 0 && fontPolicy < styleEnd)
                markup = markup.Remove(fontPolicy, rendererPolicy.Length).Insert(fontPolicy, localFonts);
        }
        if (styleEnd >= 0 && !SystemParameters.HighContrast)
        {
            var palette = Appearance.IsDark
                ? ":root{color-scheme:dark;--border:#505056;--subtle:#28282c;--muted:#b8b8c0}body{background:#1e1e1e;color:white}"
                : ":root{color-scheme:light;--border:#d8d8dd;--subtle:#f4f4f6;--muted:#606068}body{background:white;color:black}";
            markup = markup.Insert(styleEnd, palette);
        }
        var html = Encoding.UTF8.GetBytes(markup);
        var fonts = FontFiles.ToDictionary(
            file => new Uri(new Uri(documentUrl), file).AbsoluteUri, StringComparer.Ordinal);
        core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All,
            CoreWebView2WebResourceRequestSourceKinds.All);
        core.WebResourceRequested += async (_, args) =>
        {
            var url = args.Request.Uri;
            if (args.Request.Method == "GET" && args.ResourceContext == CoreWebView2WebResourceContext.Document
                && url == documentUrl)
            {
                args.Response = environment.CreateWebResourceResponse(new MemoryStream(html, writable: false),
                    200, "OK", "Content-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\n"
                    + $"Content-Security-Policy: {DocumentPolicy}\r\nX-Content-Type-Options: nosniff");
                return;
            }

            if (args.Request.Method == "GET" && args.ResourceContext == CoreWebView2WebResourceContext.Font
                && fonts.TryGetValue(url, out string? font))
            {
                var resource = Application.GetResourceStream(new Uri(Typography.ResourceRoot, "Fonts/" + font));
                if (resource != null)
                {
                    args.Response = environment.CreateWebResourceResponse(resource.Stream,
                        200, "OK", "Content-Type: font/otf\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff");
                    return;
                }
            }

            // Jede Anfrage erhält eine lokale Antwort, bevor ein Bild geladen werden kann.
            args.Response = environment.CreateWebResourceResponse(null, 403, "Blocked", "");
            if (args.Request.Method != "GET" || args.ResourceContext != CoreWebView2WebResourceContext.Image
                || !registered.TryGetValue(url, out var asset))
                return;
            var deferral = args.GetDeferral();
            try
            {
                if (!images.TryGetValue(url, out var loading))
                {
                    loading = LoadImageAsync(asset);
                    images.Add(url, loading);
                }
                var raster = await loading;
                if (lifetime.IsCancellationRequested)
                    return;
                if (raster != null)
                {
                    args.Response = environment.CreateWebResourceResponse(new MemoryStream(raster.Png, writable: false),
                        200, "OK", "Content-Type: image/png\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff");
                }
                else
                    ImageUnavailable?.Invoke();
            }
            catch (OperationCanceledException) when (lifetime.IsCancellationRequested) { }
            catch (COMException) when (lifetime.IsCancellationRequested) { }
            finally
            {
                try { deferral.Complete(); }
                catch (COMException) when (lifetime.IsCancellationRequested) { }
            }
        };

        var loaded = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        core.DOMContentLoaded += (_, _) => loaded.TrySetResult(true);
        core.NavigationCompleted += (_, args) =>
        {
            if (args.IsSuccess) loaded.TrySetResult(true);
            else loaded.TrySetException(new InvalidOperationException($"WebView2: {args.WebErrorStatus}"));
        };
        core.Navigate(documentUrl);
        if (!await loaded.Task.WaitAsync(TimeSpan.FromSeconds(30), lifetime))
            throw new InvalidOperationException();
        lifetime.ThrowIfCancellationRequested();
        Ready = true;
    }

    private async Task<PreviewRaster?> LoadImageAsync(PreviewAsset asset)
    {
        await imageSlots.WaitAsync(lifetime);
        try
        {
            var result = await PreviewData.RasterAsync(
                cli, asset.Path, "frame", 1, asset.Hash, asset.ByteCount, lifetime);
            if (result == null || result.Png.Length > MaximumCachedImageBytes - cachedImageBytes)
                return null;
            cachedImageBytes += result.Png.Length;
            return result;
        }
        catch (Exception error) when (CliBridge.IsOperationError(error) || error is FormatException)
        {
            return null;
        }
        finally
        {
            imageSlots.Release();
        }
    }

    internal async Task<int[]> FindAsync(string query, int direction)
    {
        if (!Ready)
            return [0, 0];
        var arguments = JsonSerializer.Serialize(new { query, direction });
        var result = await View.CoreWebView2.ExecuteScriptAsync(FindScript + $"({arguments})");
        return JsonSerializer.Deserialize<int[]>(result) ?? [0, 0];
    }

    internal async Task<bool> MarkAsync(string? id)
    {
        if (!Ready)
            return false;
        var result = await View.CoreWebView2.ExecuteScriptAsync(MarkScript + $"({JsonSerializer.Serialize(id)})");
        return result == "true";
    }

    // Eingaben werden als JSON-Werte übergeben. Skripte und Ereignishandler des
    // Quelldokuments bleiben deaktiviert. Hervorhebungen ändern den Text nicht.
    private const string FindScript = """
        (({query, direction}) => {
            if (!document.getElementById('pmt-host-highlight-style')) {
                const style = document.createElement('style');
                style.id = 'pmt-host-highlight-style';
                style.textContent =
                    '::highlight(pmt-find) { background: #ffe282; color: #242424; }' +
                    '::highlight(pmt-current) { background: #ff9a4f; color: #171717; }';
                document.head.append(style);
            }
            if (!query) {
                CSS.highlights.delete('pmt-find');
                CSS.highlights.delete('pmt-current');
                window.pmtFindState = null;
                return [0, 0];
            }
            let state = window.pmtFindState;
            if (!state || state.query !== query || direction === 0) {
                const escaped = query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
                const expression = new RegExp(escaped, 'giu');
                const nodes = [];
                const parts = [];
                const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
                const blocks = 'address,article,aside,blockquote,dd,details,div,dl,dt,figcaption,figure,' +
                    'footer,h1,h2,h3,h4,h5,h6,header,li,main,nav,p,pre,section,summary,td,th';
                let lastBlock;
                let offset = 0;
                for (let node = walker.nextNode(); node; node = walker.nextNode()) {
                    const parent = node.parentElement;
                    const folded = parent.closest('details:not([open])');
                    if ((folded && !parent.closest('summary')) || parent.closest('script,style,[hidden]'))
                        continue;
                    const block = parent.closest(blocks);
                    if (block !== lastBlock && nodes.length) {
                        parts.push('\n');
                        offset++;
                    }
                    lastBlock = block;
                    nodes.push({ node, offset });
                    parts.push(node.data);
                    offset += node.length;
                }
                const text = parts.join('');
                const ranges = [];
                let k = 0;
                let end = 0;
                for (const match of text.matchAll(expression)) {
                    const startOffset = match.index;
                    const endOffset = startOffset + match[0].length;
                    while (k + 1 < nodes.length && nodes[k].offset + nodes[k].node.length <= startOffset)
                        k++;
                    end = Math.max(end, k);
                    while (end + 1 < nodes.length && nodes[end].offset + nodes[end].node.length < endOffset)
                        end++;
                    const range = new Range();
                    range.setStart(nodes[k].node, startOffset - nodes[k].offset);
                    range.setEnd(nodes[end].node, endOffset - nodes[end].offset);
                    ranges.push(range);
                    if (ranges.length >= 10000)
                        break;
                }
                const highlight = new Highlight();
                for (const range of ranges)
                    highlight.add(range);
                CSS.highlights.set('pmt-find', highlight);
                state = { query, ranges, index: direction === -1 ? ranges.length - 1 : 0 };
                window.pmtFindState = state;
            } else if (state.ranges.length) {
                state.index = (state.index + direction + state.ranges.length) % state.ranges.length;
            }
            CSS.highlights.delete('pmt-current');
            if (!state.ranges.length)
                return [0, 0];
            const active = state.ranges[state.index];
            const current = new Highlight(active);
            current.priority = 1;
            CSS.highlights.set('pmt-current', current);
            const rect = active.getBoundingClientRect();
            if (rect.top < 0 || rect.bottom > innerHeight)
                window.scrollBy(0, rect.top - innerHeight / 3);
            return [state.index + 1, state.ranges.length];
        })
        """;

    private const string MarkScript = """
        ((id) => {
            const previous = window.pmtSourceTarget;
            if (previous)
                previous.style.outline = '';
            window.pmtSourceTarget = null;
            const target = id && document.getElementById(id);
            if (!target)
                return false;
            for (let section = target.closest('details'); section; section = section.parentElement.closest('details'))
                section.open = true;
            target.style.outline = '2px solid #4d86dc';
            target.scrollIntoView({ block: 'center' });
            window.pmtSourceTarget = target;
            return true;
        })
        """;

    public void Dispose()
    {
        if (disposed)
            return;
        disposed = true;
        Ready = false;
        View.Dispose();
    }
}
