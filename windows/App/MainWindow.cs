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
    private readonly Grid root = new();
    private Grid conversionPage = null!;
    private StackPanel receiptPage = null!;
    private Grid workspace = null!;
    private Grid dropPanel = null!;
    private FrameworkElement? resultPanel;
    private TextBox? resultSearch;
    private Button convertTab = null!;
    private Button receiptTab = null!;
    private Grid quickSettings = null!;
    private ContentControl destinationControl = null!;
    private ComboBox outputControl = null!;
    private bool showingReceipts;
    private StackPanel profileControls = null!;
    private Expander options = null!;
    private Border dropSurface = null!;
    private System.Windows.Shapes.Rectangle dropOutline = null!;
    private StackPanel dropContent = null!;
    private TextBlock footerVersion = null!;
    private TextBlock? status;
    private ProgressBar? progressBar;
    private Button? cancelButton;
    private Button? pauseButton;
    private CliBatchPause? batchPause;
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
        Width = 740;
        Height = 560;
        MinWidth = 620;
        MinHeight = 462;
        FontFamily = Typography.Interface;
        FontSize = 13;
        UseLayoutRounding = true;
        SnapsToDevicePixels = true;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        SetResourceReference(ForegroundProperty, "PmtText");
        AutomationProperties.SetAutomationId(this, "mainWindow");
        Appearance.Apply(preferences.Appearance);
        InitializeTitleBar();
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
            if (!showingReceipts && e.Data.GetDataPresent(DataFormats.FileDrop)
                && e.Data.GetData(DataFormats.FileDrop) is string[] paths)
                await OpenInputsAsync(paths);
        };
        BindKey(Key.O, ModifierKeys.Control, ChooseDocumentsAsync, () => CanSubmit);
        BindKey(Key.O, ModifierKeys.Control | ModifierKeys.Shift, ChooseFolderAsync, () => CanSubmit);
        BindKey(Key.F, ModifierKeys.Control, () =>
        {
            resultSearch?.Focus();
            resultSearch?.SelectAll();
            return Task.CompletedTask;
        }, () => !showingReceipts && resultSearch != null);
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
        root.RowDefinitions.Clear();
        root.RowDefinitions.Add(new RowDefinition());
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        BuildTitleBar();

        conversionPage = new Grid();
        for (int row = 0; row < 3; row++)
            conversionPage.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        conversionPage.RowDefinitions.Add(new RowDefinition());
        root.Children.Add(conversionPage);

        profileControls = new StackPanel { Margin = new Thickness(0, 0, 0, 8) };
        conversionPage.Children.Add(profileControls);
        BuildProfileRow();

        quickSettings = BuildQuickSettings();
        Grid.SetRow(quickSettings, 1);
        conversionPage.Children.Add(quickSettings);

        options = new Expander
        {
            Header = T("Conversion Options", "Konvertierungsoptionen"),
            IsExpanded = preferences.OptionsExpanded,
            Margin = new Thickness(0, 0, 0, 8),
        };
        options.SetResourceReference(StyleProperty, "PmtOptionsExpander");
        AutomationProperties.SetAutomationId(options, "conversionOptions");
        options.Expanded += (_, _) => { preferences.OptionsExpanded = true; QueueSettingsSave(); };
        options.Collapsed += (_, _) => { preferences.OptionsExpanded = false; QueueSettingsSave(); };
        options.Content = BuildOptions();
        Grid.SetRow(options, 2);
        conversionPage.Children.Add(options);
        conversionPage.SizeChanged += (_, _) => ResizeOptions();
        profileControls.SizeChanged += (_, _) => ResizeOptions();

        workspace = new Grid();
        Grid.SetRow(workspace, 3);
        conversionPage.Children.Add(workspace);
        dropPanel = new Grid();
        workspace.Children.Add(dropPanel);
        dropContent = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(16, 12, 16, 12) };
        dropSurface = new Border
        {
            CornerRadius = new CornerRadius(14),
            Child = new ScrollViewer
            {
                Content = dropContent,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            },
        };
        dropPanel.Children.Add(dropSurface);
        dropOutline = new System.Windows.Shapes.Rectangle
        {
            Margin = new Thickness(1),
            RadiusX = 13,
            RadiusY = 13,
            StrokeThickness = 1.5,
            StrokeDashArray = new DoubleCollection([4, 3.5]),
            IsHitTestVisible = false,
        };
        dropPanel.Children.Add(dropOutline);
        HighlightDrop(false);

        receiptPage = new StackPanel { Margin = new Thickness(18), VerticalAlignment = VerticalAlignment.Center };
        AddSpaced(receiptPage, Heading(T("Receipt data", "Belegdaten")));
        AddSpaced(receiptPage, CenterText(T("Extract fields from a PDF or apply a saved mask to several receipts.",
            "Felder aus einem PDF auslesen oder eine gespeicherte Maske auf mehrere Belege anwenden."), Appearance.SecondaryKey));
        var receiptTools = CenterRow();
        AddReceiptTools(receiptTools);
        MainActionRow(receiptTools, large: true);
        AddSpaced(receiptPage, receiptTools);
        root.Children.Add(receiptPage);
        SwitchWorkspace(showingReceipts);

        var footer = new DockPanel { Margin = new Thickness(0, 7, 0, 0) };
        queueButton = ActionButton("", ShowQueue, "showConversionQueue",
            T("Review pending jobs, change their order, or pause between jobs.",
                "Wartende Aufträge prüfen, umordnen oder zwischen Aufträgen anhalten."));
        queueButton.MinHeight = 24;
        queueButton.SetResourceReference(StyleProperty, "PmtMainAction");
        DockPanel.SetDock(queueButton, Dock.Right);
        footer.Children.Add(queueButton);
        footerVersion = Text("", Appearance.MutedKey, size: 11);
        footer.Children.Add(footerVersion);
        Grid.SetRow(footer, 1);
        root.Children.Add(footer);
        UpdateVersion();
        RefreshQueueDisplay();

        resultPanel = null;
        resultSearch = null;
        if (activeRun == null)
            RenderState();
        RefreshEnablement();
    }

    // Kopfzeile und Aktionsleiste bleiben bei offenen Optionen im Arbeitsbereich.
    private double OptionsHeight => conversionPage.ActualHeight > 0
        ? Math.Clamp(conversionPage.ActualHeight - profileControls.ActualHeight - quickSettings.ActualHeight - 225, 58, 180)
        : 175;

    private void ResizeOptions()
    {
        if (options.Content is ScrollViewer scroll)
            scroll.MaxHeight = OptionsHeight;
    }

    private void SwitchWorkspace(bool receipts)
    {
        showingReceipts = receipts;
        conversionPage.Visibility = receipts ? Visibility.Collapsed : Visibility.Visible;
        receiptPage.Visibility = receipts ? Visibility.Visible : Visibility.Collapsed;
        Button current = receipts ? receiptTab : convertTab;
        Button other = receipts ? convertTab : receiptTab;
        current.SetResourceReference(BackgroundProperty, Appearance.DropHighlightKey);
        other.ClearValue(BackgroundProperty);
        AutomationProperties.SetItemStatus(current, T("Selected", "Ausgewählt"));
        AutomationProperties.SetItemStatus(other, "");
    }

    private void ShowDropPanel()
    {
        if (resultPanel != null)
        {
            workspace.Children.Remove(resultPanel);
            resultPanel = null;
        }
        resultSearch = null;
        dropPanel.Visibility = Visibility.Visible;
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
        RefreshTitleBarMetrics();
    }

    private TaskCompletionSource? queueCloseDecision;

    private void OnClosing(object? sender, CancelEventArgs e)
    {
        if (queueCloseDecision != null)
        {
            e.Cancel = true;
            return;
        }
        if (!closing && pendingJobs.Count > 0)
        {
            var decision = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            queueCloseDecision = decision;
            closing = MessageBox.Show(this, T("Remove all waiting jobs and close?", "Alle wartenden Aufträge entfernen und schließen?"),
                Title, MessageBoxButton.YesNo, MessageBoxImage.Question) == MessageBoxResult.Yes;
            queueCloseDecision = null;
            decision.SetResult();
            if (!closing)
            {
                e.Cancel = true;
                _ = Dispatcher.InvokeAsync(DrainQueueAsync);
                return;
            }
            pendingJobs.Clear();
        }
        closing = true;
        if (activeRun == null)
            return;
        e.Cancel = true;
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
                preferences.ProfileHasDestination = selectedProfile.OutputDirectory != null;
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
        var accepted = !showingReceipts && e.Data.GetDataPresent(DataFormats.FileDrop) && CanSubmit;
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
        if (!CanSubmit)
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
        if (!CanSubmit)
            return;
        var picker = new OpenFileDialog
        {
            Multiselect = true,
            Title = T("Choose Documents", "Dokumente auswählen"),
            Filter = T("All files|*.*", "Alle Dateien|*.*"),
        };
        await PickInputsAsync(() => picker.ShowDialog(this) == true ? picker.FileNames : null);
    }

    private async Task ChooseFolderAsync()
    {
        if (!CanSubmit)
            return;
        var picker = new OpenFolderDialog { Title = T("Choose Folder", "Ordner auswählen") };
        await PickInputsAsync(() => picker.ShowDialog(this) == true ? [picker.FolderName] : null);
    }

    private async Task PickInputsAsync(Func<string[]?> picker)
    {
        pickingInput = true;
        string[]? paths;
        try { paths = picker(); }
        finally { pickingInput = false; }
        if (paths != null)
            await OpenInputsAsync(paths);
        else
            await DrainQueueAsync();
    }

    internal async Task ConvertAsync(IReadOnlyList<string> inputs, ContentSelection? selection = null,
        string? exactOutput = null, bool importCompleteDocument = false)
    {
        if (!CanSubmit || inputs.Count == 0)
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
            ConversionInput.IsBatch(paths), selectedProfile, importCompleteDocument, preferences.ReviewBatch);
        if (!ValidateJob(job))
            return;
        pendingJobs.Add(job);
        RefreshQueueDisplay();
        await DrainQueueAsync();
    }

    private async Task RunConversionAsync(ConversionJob job, string[]? retryInputs = null, ConversionItem[]? retained = null,
        ConversionJob? resultJob = null, ConversionItem? replacedResult = null, bool renameConflicts = false,
        JsonElement? selection = null)
    {
        DiscardClipboardDraft();
        var cancellation = new CancellationTokenSource();
        activeRun = cancellation;
        batchPause = job.Batch ? new CliBatchPause() : null;
        if (queuePaused)
            batchPause?.Request(true);
        lastRun = resultJob ?? job;
        results = retained ?? [];
        cancelled = false;
        SwitchWorkspace(false);
        ShowDropPanel();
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
        AutomationProperties.SetAutomationId(status, "conversionProgressStatus");
        AddSpaced(dropContent, status);
        cancelButton = ActionButton(T("Cancel Conversion", "Umwandlung abbrechen"), CancelRun, "cancelConversion");
        var runActions = CenterRow(cancelButton);
        if (batchPause != null)
        {
            pauseButton = AsyncButton(QueuePauseCaption, ToggleQueuePauseAsync, "pauseBatchConversion",
                T("Lets the current documents finish before pausing this batch and queued jobs.",
                    "Lässt laufende Dokumente fertig werden und hält danach den Stapel und wartende Aufträge an."));
            runActions.Children.Add(pauseButton);
        }
        if (processingQueue)
            runActions.Children.Add(AsyncButton(T("Add Files to Queue…", "Dateien einreihen…"),
                ChooseDocumentsAsync, "queueChooseFiles"));
        AddSpaced(dropContent, runActions);
        cancelButton.Focus();
        RefreshEnablement();

        try
        {
            var response = await InvokeConversionAsync(job, cancellation.Token, retryInputs,
                planSelection: selection, renameConflicts: renameConflicts, progress: new Progress<string>(line =>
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
            if (cancelled && replacedResult != null && !results.Any(item => item.Input == replacedResult.Input))
                results = [.. results, replacedResult];
            if (cancelled && retryInputs != null)
            {
                var completed = results.Select(item => item.Input).ToHashSet(StringComparer.OrdinalIgnoreCase);
                results = [.. results, .. retryInputs.Where(input => !completed.Contains(input))
                    .Select(input => ConversionItem.Parse(default, input, T("Cancelled", "Abgebrochen")))];
            }
            batchPause?.Detach();
            batchPause = null;
            pauseButton = null;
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
        await DrainQueueAsync();
    }

    private async Task<CliResponse> InvokeConversionAsync(ConversionJob job, CancellationToken cancellation,
        string[]? retryInputs = null, bool plan = false, bool renameConflicts = false, IProgress<string>? progress = null,
        JsonElement? planSelection = null)
    {
        using var expectedProfile = job.Profile is { } profile ? new ProfileSnapshot(profile.Data) : null;
        using var expectedSource = job.Selection is { SourceIdentity.ValueKind: JsonValueKind.Object } selection
            ? new ProfileSnapshot(selection.SourceIdentity) : null;
        using var retryList = retryInputs == null ? null : new ProfileSnapshot(planSelection ?? JsonSerializer.SerializeToElement(retryInputs));
        string? destination = job.ExactOutput;
        if (destination == null && job.Options.Destination is { } parent)
            destination = job.Batch ? parent : Path.Combine(parent, OutputName(job.Inputs[0], job.Options.Textbundle));
        var arguments = new List<string> { "--json", plan ? "--plan" : "--progress" };
        if (renameConflicts)
            arguments.Add("--rename-conflicts");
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
        return await Cli.RunAsync(arguments, cancellation, progress, batchPause: plan ? null : batchPause);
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
        batchPause?.Detach();
        RefreshQueueDisplay();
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
        string message = progress.FilesTotal > 0
            ? T($"Completed {progress.FilesDone} of {progress.FilesTotal} documents", $"{progress.FilesDone} von {progress.FilesTotal} Dokumenten fertig")
                + Environment.NewLine + current : current;
        if (queuePaused && batchPause != null)
            message += Environment.NewLine + T("Pause requested after running documents.",
                "Pause nach laufenden Dokumenten angefordert.");
        Announce(status, message);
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
        quickSettings.IsEnabled = CanOpen;
        receiptTab.IsEnabled = CanOpen;
        if (resultPanel == null)
            dropContent.IsEnabled = CanOpen || activeRun != null;
        foreach (var item in documentMenuActions)
            item.IsEnabled = CanOpen;
        RefreshQueueDisplay();
        CommandManager.InvalidateRequerySuggested();
    }

    private static string OutputName(string input, bool textbundle) =>
        Path.GetFileNameWithoutExtension(input) + (textbundle ? ".textbundle" : "-markdown");

    private sealed record ConversionJob(string[] Inputs, ContentSelection? Selection, string? ExactOutput,
        ConversionPreferences Options, bool Batch, ProfileEntry? Profile, bool ImportCompleteDocument, bool ReviewBatch);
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
