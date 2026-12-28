using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using Microsoft.Win32;

namespace PoorMansText;

public sealed partial class MainWindow : Window
{
    internal CliBridge Cli { get; } = new();
    internal bool HasWorkingCli => version.Length != 0;
    private readonly Preferences preferences = Preferences.Load();
    private ConversionPreferences Options => preferences.Conversion;
    private readonly DockPanel root = new();
    private StackPanel profileControls = null!;
    private Expander options = null!;
    private Border dropSurface = null!;
    private System.Windows.Shapes.Rectangle dropOutline = null!;
    private StackPanel dropContent = null!;
    private TextBlock footerVersion = null!;
    private TextBlock? status;
    private ProgressBar? progressBar;
    private Button? cancelButton;
    private CancellationTokenSource? activeRun;
    private ConversionJob? lastRun;
    private ConversionItem[] results = [];
    private bool cancelled;
    private bool closing;
    private bool inspecting;
    private bool CanOpen => activeRun == null && !inspecting && !closing;
    private string? openRejection;
    private string version = "";
    private DispatcherTimerSave? deferredSave;
    private readonly List<MenuItem> documentMenuActions = [];
    private const int ApplicationMenuCommand = 0x1f0;
    private Menu applicationMenu = null!;
    private IInputElement? previousMenuFocus;
    private IntPtr systemMenu;
    private bool altPressed;

    partial void AddClipboardTools(StackPanel panel);
    partial void AddClipboardMenu(Menu menu);
    partial void DiscardClipboardDraft();
    partial void AddReceiptTools(WrapPanel panel);
    partial void AddResultTools(WrapPanel panel, ConversionItem result, string markdown);

    public MainWindow()
    {
        CleanUpdateDownloads();
        Title = "Poor Man's Text";
        Width = 620;
        Height = 452;
        MinWidth = 560;
        MinHeight = 430;
        FontFamily = Typography.Interface;
        FontSize = 13;
        UseLayoutRounding = true;
        SnapsToDevicePixels = true;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        SetResourceReference(BackgroundProperty, Appearance.BackgroundKey);
        SetResourceReference(ForegroundProperty, "PmtText");
        AutomationProperties.SetAutomationId(this, "mainWindow");
        Content = root;
        Appearance.Apply(preferences.Appearance);
        SourceInitialized += (_, _) =>
        {
            Appearance.InitializeWindow(this);
            AttachApplicationMenu();
        };
        PreviewKeyDown += HandleMenuKeyDown;
        PreviewKeyUp += (_, e) =>
        {
            if (altPressed && (e.Key == Key.System ? e.SystemKey : e.Key) is Key.LeftAlt or Key.RightAlt)
            {
                altPressed = false;
                ShowApplicationMenu();
                e.Handled = true;
            }
        };
        Deactivated += (_, _) => altPressed = false;
        SystemEvents.UserPreferenceChanged += SystemPreferenceChanged;
        Closed += (_, _) =>
        {
            SystemEvents.UserPreferenceChanged -= SystemPreferenceChanged;
            checking?.Cancel();
            deferredSave?.Stop();
            SaveSettings();
        };
        Closing += OnClosing;
        AllowDrop = true;
        PreviewDragOver += OnDragOver;
        DragLeave += (_, _) => HighlightDrop(false);
        Drop += async (_, e) =>
        {
            e.Handled = true;
            HighlightDrop(false);
            if (e.Data.GetDataPresent(DataFormats.FileDrop) && e.Data.GetData(DataFormats.FileDrop) is string[] paths)
                await OpenInputsAsync(paths);
        };
        BindKey(Key.O, ModifierKeys.Control, ChooseDocumentsAsync);
        BindKey(Key.O, ModifierKeys.Control | ModifierKeys.Shift, ChooseFolderAsync);
        BindKey(Key.Escape, ModifierKeys.None, () => { CancelRun(); return Task.CompletedTask; }, () => activeRun != null);
        Build();
    }

    // Die Profilliste enthält bereits die CLI-Version. Eine zusätzliche
    // Werkzeugprüfung würde jeden Start um mehrere Sandbox-Prozesse verzögern.
    internal async Task InitializeAsync()
    {
        inspecting = true;
        RefreshEnablement();
        try
        {
            await RefreshProfilesAsync();
            await RestoreProfileAsync();
        }
        finally
        {
            inspecting = false;
            RefreshEnablement();
        }
    }

    internal string T(string en, string de) =>
        preferences.Language == "de"
        || preferences.Language == "system" && CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "de" ? de : en;

    private void Build()
    {
        Cli.DisplayLanguage = T("en", "de");
        root.Children.Clear();
        var page = new StackPanel { Margin = new Thickness(32) };
        var viewport = new ScrollViewer
        {
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = page,
        };
        viewport.SetResourceReference(StyleProperty, "PmtMainScrollViewer");
        root.Children.Add(viewport);

        var headerHost = new Grid { Margin = new Thickness(0, 0, 0, 24) };
        var header = new DockPanel { Height = 44 };
        headerHost.Children.Add(header);
        var logo = DocumentMark(isDrop: false);
        logo.Margin = new Thickness(0, 1, 17, -1);
        DockPanel.SetDock(logo, Dock.Left);
        header.Children.Add(logo);
        var headerText = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        var title = Text("Poor Man's Text", size: 22, weight: FontWeights.Bold);
        title.LineHeight = 26;
        title.LineStackingStrategy = LineStackingStrategy.BlockLineHeight;
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        headerText.Children.Add(title);
        var subtitle = Text(T("Convert files to Markdown", "Dateien in Markdown umwandeln"), Appearance.SecondaryKey, 13.4);
        subtitle.LineHeight = 16;
        subtitle.LineStackingStrategy = LineStackingStrategy.BlockLineHeight;
        subtitle.Margin = new Thickness(0, 2, 0, 0);
        headerText.Children.Add(subtitle);
        header.Children.Add(headerText);
        applicationMenu = BuildMenu();
        applicationMenu.VerticalAlignment = VerticalAlignment.Top;
        applicationMenu.HorizontalAlignment = HorizontalAlignment.Right;
        applicationMenu.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(applicationMenu, "applicationMenu");
        applicationMenu.AddHandler(MenuItem.SubmenuClosedEvent, new RoutedEventHandler((sender, args) =>
            _ = Dispatcher.InvokeAsync(() =>
            {
                if (!applicationMenu.Items.OfType<MenuItem>().Any(item => item.IsSubmenuOpen))
                    HideApplicationMenu();
            })));
        headerHost.Children.Add(applicationMenu);
        page.Children.Add(headerHost);
        UpdateSystemMenuTitle();

        profileControls = new StackPanel { Margin = new Thickness(0, 0, 0, 24) };
        page.Children.Add(profileControls);
        BuildProfileRow();

        options = new Expander
        {
            Header = T("Conversion Options", "Konvertierungsoptionen"),
            IsExpanded = preferences.OptionsExpanded,
            Margin = new Thickness(0, 0, 0, 24),
        };
        options.SetResourceReference(StyleProperty, "PmtOptionsExpander");
        AutomationProperties.SetAutomationId(options, "conversionOptions");
        options.Expanded += (_, _) => { preferences.OptionsExpanded = true; QueueSettingsSave(); };
        options.Collapsed += (_, _) => { preferences.OptionsExpanded = false; QueueSettingsSave(); };
        options.Content = BuildOptions();
        page.Children.Add(options);

        var drop = new Grid();
        dropSurface = new Border
        {
            CornerRadius = new CornerRadius(18),
            Padding = new Thickness(28, 29, 28, 29),
            Child = new StackPanel { VerticalAlignment = VerticalAlignment.Center },
        };
        dropContent = (StackPanel)dropSurface.Child;
        drop.Children.Add(dropSurface);
        dropOutline = new System.Windows.Shapes.Rectangle
        {
            Margin = new Thickness(1),
            RadiusX = 17,
            RadiusY = 17,
            StrokeThickness = 2,
            StrokeDashArray = new DoubleCollection([4, 3.5]),
            IsHitTestVisible = false,
        };
        drop.Children.Add(dropOutline);
        HighlightDrop(false);
        page.Children.Add(drop);

        var footer = new DockPanel { Margin = new Thickness(0, 24, 0, 0), LastChildFill = false };
        footerVersion = Text("", Appearance.MutedKey, size: 11);
        UpdateVersion();
        DockPanel.SetDock(footerVersion, Dock.Left);
        footer.Children.Add(footerVersion);
        var backend = Text(T("Pandoc for text documents, mail, and ENEX",
            "Pandoc für Textdokumente, E-Mail und ENEX"), Appearance.MutedKey, size: 11);
        DockPanel.SetDock(backend, Dock.Right);
        footer.Children.Add(backend);
        page.Children.Add(footer);

        if (activeRun == null)
            RenderState();
        RefreshEnablement();
    }

    private Menu BuildMenu()
    {
        var menu = new Menu();
        documentMenuActions.Clear();
        var file = new MenuItem { Header = T("_File", "_Datei") };
        file.Items.Add(MenuAction(T("_Open Documents…", "Dokumente ö_ffnen…"), T("Ctrl+O", "Strg+O"), ChooseDocumentsAsync));
        file.Items.Add(MenuAction(T("Open _Folder…", "_Ordner öffnen…"), T("Ctrl+Shift+O", "Strg+Umschalt+O"), ChooseFolderAsync));
        file.Items.Add(MenuAction(T("Select _Content…", "_Inhalte auswählen…"), "", ChooseContentAsync));
        file.Items.Add(new Separator());
        var settings = new MenuItem { Header = T("_Settings…", "_Einstellungen…") };
        AutomationProperties.SetAutomationId(settings, "showSettings");
        settings.Click += (_, _) => ShowSettings();
        file.Items.Add(settings);
        documentMenuActions.Add(settings);
        AddUpdateMenu(file);
        var exit = new MenuItem { Header = T("E_xit", "_Beenden"), InputGestureText = "Alt+F4" };
        exit.Click += (_, _) => Close();
        file.Items.Add(exit);
        menu.Items.Add(file);
        AddClipboardMenu(menu);
        return menu;
    }

    private void AttachApplicationMenu()
    {
        var handle = new WindowInteropHelper(this).Handle;
        systemMenu = GetSystemMenu(handle, false);
        if (systemMenu != IntPtr.Zero)
            _ = InsertMenuW(systemMenu, 0, 0x0400, ApplicationMenuCommand, MenuCaption());
        HwndSource.FromHwnd(handle)?.AddHook((IntPtr hwnd, int message, IntPtr wParam, IntPtr lParam, ref bool handled) =>
        {
            if (message == 0x0112 && (wParam.ToInt64() & 0xfff0) == ApplicationMenuCommand)
            {
                handled = true;
                _ = Dispatcher.InvokeAsync(() => ShowApplicationMenu());
            }
            return IntPtr.Zero;
        });
    }

    private string MenuCaption() => T("Application menu (F10)", "Anwendungsmenü (F10)");

    private void UpdateSystemMenuTitle()
    {
        if (systemMenu != IntPtr.Zero)
            _ = ModifyMenuW(systemMenu, ApplicationMenuCommand, 0, ApplicationMenuCommand, MenuCaption());
    }

    private void HandleMenuKeyDown(object sender, KeyEventArgs e)
    {
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        if (key is Key.LeftAlt or Key.RightAlt)
        {
            altPressed = true;
            return;
        }
        altPressed = false;
        if (key == Key.F10 && Keyboard.Modifiers == ModifierKeys.None)
        {
            ShowApplicationMenu();
            e.Handled = true;
        }
        else if (Keyboard.Modifiers == ModifierKeys.Alt && (key == (T("en", "de") == "de" ? Key.D : Key.F)
            || key == (T("en", "de") == "de" ? Key.B : Key.E)))
        {
            ShowApplicationMenu(key is Key.B or Key.E ? 1 : 0);
            e.Handled = true;
        }
    }

    private void ShowApplicationMenu(int index = 0)
    {
        if (index >= applicationMenu.Items.Count || applicationMenu.Items[index] is not MenuItem item)
            return;
        if (applicationMenu.Visibility != Visibility.Visible)
            previousMenuFocus = Keyboard.FocusedElement;
        applicationMenu.Visibility = Visibility.Visible;
        item.BringIntoView();
        item.Focus();
        item.IsSubmenuOpen = true;
    }

    private void HideApplicationMenu()
    {
        if (applicationMenu.Visibility != Visibility.Visible)
            return;
        applicationMenu.Visibility = Visibility.Collapsed;
        if (previousMenuFocus != null && (Keyboard.FocusedElement == null || !IsKeyboardFocusWithin))
            Keyboard.Focus(previousMenuFocus);
        previousMenuFocus = null;
    }

    [DllImport("user32.dll")] private static extern IntPtr GetSystemMenu(IntPtr hwnd, bool revert);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern bool InsertMenuW(IntPtr menu, uint position, uint flags, uint id, string caption);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern bool ModifyMenuW(IntPtr menu, uint position, uint flags, uint id, string caption);

    private MenuItem MenuAction(string title, string keys, Func<Task> action)
    {
        var item = new MenuItem { Header = title, InputGestureText = keys };
        item.Click += async (_, _) => await action();
        documentMenuActions.Add(item);
        return item;
    }

    private void BindKey(Key key, ModifierKeys modifiers, Func<Task> action, Func<bool>? available = null)
    {
        var command = new RoutedCommand();
        InputBindings.Add(new KeyBinding(command, key, modifiers));
        CommandBindings.Add(new CommandBinding(command, async (_, _) => await action(),
            (_, e) => { e.CanExecute = (available ?? (() => CanOpen))(); e.Handled = true; }));
    }

    private void SystemPreferenceChanged(object sender, UserPreferenceChangedEventArgs e)
    {
        if (e.Category is UserPreferenceCategory.General or UserPreferenceCategory.Color
            or UserPreferenceCategory.Accessibility or UserPreferenceCategory.VisualStyle)
            _ = Dispatcher.InvokeAsync(RefreshAppearance);
    }

    private void RefreshAppearance()
    {
        Appearance.Apply(preferences.Appearance);
        Appearance.ApplyCaption(this);
    }

    private void OnClosing(object? sender, CancelEventArgs e)
    {
        if (activeRun == null)
            return;
        e.Cancel = true;
        closing = true;
        CancelRun();
    }

    private void QueueSettingsSave()
    {
        deferredSave ??= new DispatcherTimerSave(SaveSettings);
        deferredSave.Schedule();
    }

    private void SaveSettings()
    {
        try
        {
            if (selectedProfile != null)
            {
                preferences.ProfileName = selectedProfile.Name;
                preferences.ProfileRevision = ProfileRevision(selectedProfile);
                preferences.PreviousDestination = previousProfileDestination;
            }
            preferences.Save();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            Trace.TraceWarning(error.Message);
        }
    }

    private void UpdateVersion() => footerVersion.Text =
        string.IsNullOrEmpty(version) ? "" : T($"Version {version}", $"Version {version}");

    private void OnDragOver(object sender, DragEventArgs e)
    {
        var accepted = e.Data.GetDataPresent(DataFormats.FileDrop) && CanOpen;
        e.Effects = accepted ? DragDropEffects.Copy : DragDropEffects.None;
        HighlightDrop(accepted);
        e.Handled = true;
    }

    private void HighlightDrop(bool active)
    {
        dropSurface.SetResourceReference(Border.BackgroundProperty,
            active ? Appearance.DropHighlightKey : Appearance.SurfaceKey);
        dropOutline.SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty,
            active ? Appearance.DropOutlineKey : Appearance.OutlineKey);
    }

    internal async Task OpenInputsAsync(IReadOnlyList<string> inputs)
    {
        if (!CanOpen)
        {
            openRejection = T("Wait for the current operation before opening more files.",
                "Warte, bis der laufende Vorgang abgeschlossen ist.");
            if (status != null)
                Announce(status, openRejection);
            return;
        }
        openRejection = null;
        await ConvertAsync(inputs);
    }

    private async Task ChooseDocumentsAsync()
    {
        if (!CanOpen)
            return;
        var picker = new OpenFileDialog
        {
            Multiselect = true,
            Title = T("Choose Documents", "Dokumente auswählen"),
            Filter = T("All files|*.*", "Alle Dateien|*.*"),
        };
        if (picker.ShowDialog(this) == true)
            await OpenInputsAsync(picker.FileNames);
    }

    private async Task ChooseFolderAsync()
    {
        if (!CanOpen)
            return;
        var picker = new OpenFolderDialog { Title = T("Choose Folder", "Ordner auswählen") };
        if (picker.ShowDialog(this) == true)
            await OpenInputsAsync([picker.FolderName]);
    }

    internal async Task ConvertAsync(IReadOnlyList<string> inputs, ContentSelection? selection = null,
        string? exactOutput = null, bool importCompleteDocument = false)
    {
        if (!CanOpen || inputs.Count == 0)
            return;
        string[] paths;
        try
        {
            paths = inputs.Select(path => Path.TrimEndingDirectorySeparator(Path.GetFullPath(path)))
                .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        }
        catch (Exception error) when (error is ArgumentException or IOException or NotSupportedException)
        {
            ShowError(error.Message);
            return;
        }

        var job = new ConversionJob(paths, selection, exactOutput, Options with { },
            ConversionInput.IsBatch(paths), selectedProfile, importCompleteDocument);
        await RunConversionAsync(job);
    }

    private async Task RunConversionAsync(ConversionJob job, string[]? retryInputs = null, ConversionItem[]? retained = null)
    {
        if (unresolvedProfile != null)
        {
            ShowError(UnresolvedProfileMessage);
            return;
        }
        if (job.Batch && job.Profile?.OutputDirectory != null && job.Options.Destination == null && job.ExactOutput == null)
        {
            ShowError(T("Choose a destination folder before running a batch with this profile.",
                "Wähle für den Stapellauf mit diesem Profil zuerst einen Zielordner."));
            return;
        }
        DiscardClipboardDraft();
        var cancellation = new CancellationTokenSource();
        activeRun = cancellation;
        lastRun = job;
        results = retained ?? [];
        cancelled = false;
        dropContent.Children.Clear();
        AddSpaced(dropContent, Heading(job.Batch
            ? T("Converting documents…", "Dokumente werden umgewandelt…")
            : T($"Converting {Path.GetFileName(job.Inputs[0])}…", $"{Path.GetFileName(job.Inputs[0])} wird umgewandelt…")));
        AddSpaced(dropContent, CenterText(job.Batch
            ? T("The source documents are left unchanged.", "Die Quelldokumente bleiben unverändert.")
            : T("The source document is left unchanged.", "Das Quelldokument bleibt unverändert."),
            Appearance.SecondaryKey));
        progressBar = new ProgressBar
        {
            IsIndeterminate = true, Height = 5, MaxWidth = 320,
            HorizontalAlignment = HorizontalAlignment.Stretch, Minimum = 0, Maximum = 1,
        };
        AutomationProperties.SetName(progressBar, T("Conversion progress", "Fortschritt der Umwandlung"));
        AddSpaced(dropContent, progressBar);
        status = CenterText(T("Preparing conversion…", "Umwandlung wird vorbereitet…"), Appearance.SecondaryKey);
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        AddSpaced(dropContent, status);
        cancelButton = ActionButton(T("Cancel Conversion", "Umwandlung abbrechen"), CancelRun, "cancelConversion");
        AddSpaced(dropContent, CenterRow(cancelButton));
        cancelButton.Focus();
        RefreshEnablement();

        try
        {
            using var expectedProfile = job.Profile is { } profile ? new ProfileSnapshot(profile.Data) : null;
            using var expectedSource = job.Selection is { SourceIdentity.ValueKind: JsonValueKind.Object } selection
                ? new ProfileSnapshot(selection.SourceIdentity) : null;
            using var retryList = retryInputs == null ? null : new ProfileSnapshot(JsonSerializer.SerializeToElement(retryInputs));
            string? destination = job.ExactOutput;
            if (destination == null && job.Options.Destination is { } parent)
                destination = job.Batch ? parent : Path.Combine(parent, OutputName(job.Inputs[0], job.Options.Textbundle));
            var arguments = new List<string> { "--json", "--progress" };
            if (job.Profile != null)
            {
                arguments.AddRange(["--profiles-directory", Preferences.ProfilesDirectory,
                    "--profile", job.Profile.Name, "--expected-profile", expectedProfile!.FileName]);
                if (job.Profile.Local)
                    arguments.Add("--profile-local");
            }
            if (expectedSource != null)
                arguments.AddRange(["--expected-source", expectedSource.FileName]);
            arguments.AddRange(job.Options.Arguments(job.Selection, applyProfile: job.Profile != null,
                importCompleteDocument: job.ImportCompleteDocument));
            if (destination != null)
                arguments.AddRange(["--output", destination]);
            if (retryList != null)
                arguments.AddRange(["--retry-inputs", retryList.FileName]);
            arguments.Add("--");
            arguments.AddRange(job.Inputs);
            var response = await Cli.RunAsync(arguments, cancellation.Token, new Progress<string>(line =>
            {
                if (activeRun == cancellation && !cancellation.IsCancellationRequested)
                    UpdateProgress(ConversionProgress.Parse(line));
            }));
            cancelled = response.Cancelled;
            var entries = response.Data.Field("results");
            var fallbackError = response.Error.Length > 0 ? response.Error
                : T($"Conversion ended with status {response.ExitCode}.", $"Umwandlung endete mit Status {response.ExitCode}.");
            if (entries.ValueKind == JsonValueKind.Array)
                results = results.Concat(entries.EnumerateArray()
                    .Select(entry => ConversionItem.Parse(entry, "", fallbackError))).ToArray();
            else if (!cancelled || response.Data.IsTrue("ok"))
            {
                results = [.. results, .. ConversionItem.JobResult(response.Data, job.Batch, job.Inputs[0],
                    retryInputs, fallbackError)];
            }
        }
        catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
        {
            cancelled = true;
        }
        catch (Exception error) when (CliBridge.IsOperationError(error))
        {
            results = [.. results, .. ConversionItem.JobResult(default, job.Batch, job.Inputs[0],
                retryInputs, DescribeError(error))];
        }
        finally
        {
            if (cancelled && retryInputs != null)
            {
                var completed = results.Select(item => item.Input).ToHashSet(StringComparer.OrdinalIgnoreCase);
                results = [.. results, .. retryInputs.Where(input => !completed.Contains(input))
                    .Select(input => ConversionItem.Parse(default, input, T("Cancelled", "Abgebrochen")))];
            }
            activeRun = null;
            cancellation.Dispose();
            status = null;
            progressBar = null;
            cancelButton = null;
            if (closing)
                Close();
            else
            {
                RefreshEnablement();
                RenderState();
            }
        }
    }

    private string DescribeError(Exception error) => error is FileNotFoundException { FileName: { } path }
        && string.Equals(path, CliBridge.Executable, StringComparison.OrdinalIgnoreCase)
        ? T("The installed conversion tool poormans-text.exe is missing.",
            "Das installierte Konvertierungsprogramm poormans-text.exe fehlt.") : error.Message;

    private void CancelRun()
    {
        if (activeRun is not { IsCancellationRequested: false } run)
            return;
        run.Cancel();
        if (status != null)
            Announce(status, T("Cancelling…", "Wird abgebrochen…"));
        if (cancelButton != null)
        {
            cancelButton.IsEnabled = false;
            cancelButton.Content = T("Cancelling…", "Wird abgebrochen…");
        }
    }

    private void UpdateProgress(ConversionProgress progress)
    {
        if (status == null || progressBar == null)
            return;
        int maximum = progress.FilesTotal > 0 ? progress.FilesTotal : progress.Total;
        int completed = progress.FilesTotal > 0 ? progress.FilesDone : progress.Done;
        progressBar.IsIndeterminate = maximum <= 0;
        if (maximum > 0)
        {
            progressBar.Maximum = maximum;
            progressBar.Value = Math.Clamp(completed, 0, maximum);
        }
        var detail = progress.Total > 0 ? $"{ProgressUnit(progress.Unit)} {Math.Min(progress.Done + 1, progress.Total)}/{progress.Total}"
            : ProgressPhase(progress.Phase);
        string current = string.IsNullOrEmpty(progress.File) ? detail : $"{progress.File} · {detail}";
        Announce(status, progress.FilesTotal > 0
            ? T($"Completed {progress.FilesDone} of {progress.FilesTotal} documents", $"{progress.FilesDone} von {progress.FilesTotal} Dokumenten fertig")
                + Environment.NewLine + current : current);
    }

    private string ProgressUnit(string unit) => unit switch
    {
        "page" => T("Page", "Seite"), "sheet" => T("Sheet", "Blatt"), "slide" => T("Slide", "Folie"),
        "cell" => T("Cell", "Zelle"), "note" => T("Note", "Notiz"), "message" => T("Message", "Nachricht"),
        "chapter" => T("Chapter", "Kapitel"), "frame" => T("Frame", "Bild"), "file" => T("File", "Datei"), _ => unit,
    };

    private string ProgressPhase(string phase) => phase.ToLowerInvariant() switch
    {
        "preparing" or "preparingoutput" => T("Preparing output…", "Ausgabe wird vorbereitet…"),
        "reading" or "detectinginput" => T("Reading source…", "Quelle wird gelesen…"),
        "recognizing" or "ocr" => T("Recognizing text…", "Text wird erkannt…"),
        "converting" or "batch" => T("Converting…", "Wird umgewandelt…"),
        "writing" or "publishing" => T("Writing result…", "Ergebnis wird gespeichert…"),
        "finished" => T("Finished", "Fertig"),
        _ => phase,
    };

    private void RefreshEnablement()
    {
        options.IsEnabled = CanOpen;
        profileControls.IsEnabled = CanOpen;
        foreach (var item in documentMenuActions)
            item.IsEnabled = CanOpen;
        CommandManager.InvalidateRequerySuggested();
    }

    private static string OutputName(string input, bool textbundle) =>
        Path.GetFileNameWithoutExtension(input) + (textbundle ? ".textbundle" : "-markdown");

    private sealed record ConversionJob(string[] Inputs, ContentSelection? Selection, string? ExactOutput,
        ConversionPreferences Options, bool Batch, ProfileEntry? Profile, bool ImportCompleteDocument);
}

internal sealed class DispatcherTimerSave
{
    private readonly System.Windows.Threading.DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(350) };

    internal DispatcherTimerSave(Action action)
    {
        timer.Tick += (_, _) => { timer.Stop(); action(); };
    }

    internal void Schedule() { timer.Stop(); timer.Start(); }
    internal void Stop() => timer.Stop();
}
