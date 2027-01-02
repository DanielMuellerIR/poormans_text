using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Microsoft.Win32;

namespace PoorMansText;

public sealed partial class MainWindow
{
    private sealed record ProfileEntry(string Name, string Scope, JsonElement Data)
    {
        internal bool Local => Scope is "local" or "localDocumentBound";
        internal bool Bound => Scope is "documentBound" or "localDocumentBound";
        internal string? OutputDirectory => Data.Field("localTargets").String("outputDirectory");
    }

    private ProfileEntry[] profileList = [];
    private ProfileEntry? selectedProfile;
    private ConversionPreferences? loadedProfileOptions;
    private bool HasUnsavedProfileChanges => selectedProfile != null
        && loadedProfileOptions?.HasSameProfileOptions(Options) != true;
    private TextBlock? profileNotice;
    private Button? resetProfile;
    private string? profileLoadError;
    private string? unresolvedProfile;
    private string UnresolvedProfileMessage => T(
        "The profile needs confirmation. Reload it or choose Current settings.",
        "Das Profil muss bestätigt werden. Lade es neu oder wähle Aktuelle Einstellungen.");

    // Die CLI gibt sortiertes JSON aus. Den geprüften Stand wiedererkennen,
    // ohne lokale Werkzeugpfade in den Einstellungen zu duplizieren.
    private static string ProfileRevision(ProfileEntry entry) => Convert.ToHexString(
        System.Security.Cryptography.SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(entry.Data)));

    private async Task RestoreProfileAsync()
    {
        if (preferences.ProfileName is not { Length: > 0 } name)
            return;
        unresolvedProfile = name;
        previousProfileDestination = preferences.PreviousDestination;
        try
        {
            // Lokale Ziele und Programme nach jedem Neustart erneut freigeben.
            if (profileList.Any(entry => entry.Name == name && !entry.Local))
            {
                var stored = await ReadProfileAsync(name, this);
                if (stored is { Local: false } && ProfileRevision(stored) == preferences.ProfileRevision)
                {
                    // Die aktuellen Werte können ungespeicherte Änderungen enthalten.
                    var original = Options with { };
                    original.ApplyProfile(stored.Data.Field("options"));
                    loadedProfileOptions = original;
                    selectedProfile = stored;
                    unresolvedProfile = null;
                    options.Content = BuildOptions();
                    RefreshQuickSettings();
                }
            }
        }
        catch (Exception error) when (IsOperationError(error))
        {
            profileLoadError = DescribeError(error);
        }
        BuildProfileRow();
    }

    private void ForgetProfile()
    {
        ReleaseProfileDestination();
        selectedProfile = null;
        loadedProfileOptions = null;
        unresolvedProfile = preferences.ProfileName = preferences.ProfileRevision = preferences.PreviousDestination = null;
        preferences.ProfileHasDestination = false;
        options.Content = BuildOptions();
        RefreshQuickSettings();
        OptionsChanged();
        BuildProfileRow();
    }

    private void BuildProfileRow()
    {
        profileControls.Children.Clear();
        var row = new DockPanel();
        var manage = AsyncButton(T("Manage Profiles…", "Profile verwalten …"), ManageProfilesAsync, "manageProfiles");
        manage.SetResourceReference(StyleProperty, "PmtMainAction");
        manage.Margin = new Thickness(8, 0, 0, 0);
        manage.MinHeight = manage.Height = 21;
        manage.FontSize = CompactFontSize;
        manage.Padding = new Thickness(7, 0, 7, 0);
        DockPanel.SetDock(manage, Dock.Right);
        row.Children.Add(manage);
        resetProfile = ActionButton(T("Reset Changes", "Änderungen zurücksetzen"), ResetLoadedProfile,
            "resetProfileOptions", T("Restores the saved conversion options of this profile.",
                "Stellt die gespeicherten Konvertierungsoptionen dieses Profils wieder her."));
        resetProfile.SetResourceReference(StyleProperty, "PmtMainAction");
        resetProfile.Margin = new Thickness(8, 0, 0, 0);
        resetProfile.MinHeight = resetProfile.Height = 21;
        resetProfile.FontSize = CompactFontSize;
        DockPanel.SetDock(resetProfile, Dock.Right);
        row.Children.Add(resetProfile);
        var entries = profileList.Select(entry => (entry.Name, entry.Name))
            .Prepend(("", T("Current settings", "Aktuelle Einstellungen"))).ToArray();
        if (unresolvedProfile != null)
            entries = entries.Prepend(("\0", unresolvedProfile + " ⚠")).ToArray();
        var picker = Choice("conversionProfile", unresolvedProfile != null ? "\0" : selectedProfile?.Name ?? "",
            name => _ = ChangeProfileAsync(name), T("Loads saved conversion settings.", "Lädt gespeicherte Konvertierungseinstellungen."), entries);
        var label = new Label
        {
            Content = Text(T("Profile", "Profil"), size: CompactFontSize), Target = picker,
            Padding = new Thickness(0, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center,
        };
        AutomationProperties.SetLabeledBy(picker, label);
        DockPanel.SetDock(label, Dock.Left);
        row.Children.Add(label);
        row.Children.Add(picker);
        profileControls.Children.Add(row);
        profileNotice = Text("", Appearance.MutedKey, 11);
        profileNotice.Margin = new Thickness(0, 6, 0, 0);
        AutomationProperties.SetAutomationId(profileNotice, "profileNotice");
        profileControls.Children.Add(profileNotice);
        UpdateProfileNotice();
    }

    private void UpdateProfileNotice()
    {
        if (profileNotice == null)
            return;
        if (resetProfile != null)
            resetProfile.Visibility = HasUnsavedProfileChanges ? Visibility.Visible : Visibility.Collapsed;
        var messages = new List<string>();
        if (unresolvedProfile != null)
            messages.Add(UnresolvedProfileMessage);
        if (HasUnsavedProfileChanges)
            messages.Add(T("Unsaved profile changes", "Ungespeicherte Profiländerungen"));
        if (selectedProfile is { Bound: true })
            messages.Add(T("Bound to one document. Choose Current settings to use the options without the document binding.",
                "An ein Dokument gebunden. Unter Aktuelle Einstellungen stehen die Optionen ohne Dokumentbindung bereit."));
        if (selectedProfile?.OutputDirectory != null)
            messages.Add(T("The local profile uses an exact output folder.",
                "Das lokale Profil verwendet einen festen Ausgabeordner."));
        if (profileLoadError != null)
            messages.Add(profileLoadError);
        profileNotice.Text = string.Join(Environment.NewLine, messages);
        profileNotice.ToolTip = messages.Count > 0 ? profileNotice.Text : null;
        profileNotice.MaxHeight = 43;
        profileNotice.Visibility = messages.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void ResetLoadedProfile()
    {
        if (selectedProfile is not { } profile || loadedProfileOptions == null)
            return;
        Options.ApplyProfile(profile.Data.Field("options"));
        options.Content = BuildOptions();
        RefreshQuickSettings();
        OptionsChanged();
    }

    private void CompareProfile(ProfileEntry profile, Window owner)
    {
        var stored = Options with { };
        stored.ApplyProfile(profile.Data.Field("options"));
        var current = Options;
        string YesNo(bool value) => value ? T("Yes", "Ja") : T("No", "Nein");
        string Enabled(string value) => value switch
        {
            "off" => T("Off", "Aus"),
            "always" => T("Always", "Immer"),
            "auto" => T("Automatic", "Automatisch"),
            _ => T("On", "An"),
        };
        string Tables(string value) => value == "tsv" ? T("Tab-separated text", "Tabgetrennter Text") : T("Markdown", "Markdown");
        string Changes(string value) => value switch
        {
            "mark" => T("Mark", "Markieren"), "reject" => T("Reject", "Ablehnen"), _ => T("Accept", "Annehmen"),
        };
        string Method(string value) => value == "structured" ? T("Structured", "Strukturiert") : T("Standard", "Standard");
        string Order(string value) => value == "legacy" ? T("Legacy", "Bisherig") : T("Automatic", "Automatisch");
        string Output(bool value) => value ? "Textbundle" : T("Markdown folder", "Markdown-Ordner");
        (string Label, string Saved, string Current, Action Apply)[] values =
        [
            (T("Tables", "Tabellen"), Tables(stored.Spreadsheet), Tables(current.Spreadsheet), () => current.Spreadsheet = stored.Spreadsheet),
            (T("DOCX text changes", "DOCX-Textänderungen"), Changes(stored.DocxChanges), Changes(current.DocxChanges), () => current.DocxChanges = stored.DocxChanges),
            (T("Image OCR", "Texterkennung in Bildern"), Enabled(stored.ImageOcr), Enabled(current.ImageOcr), () => current.ImageOcr = stored.ImageOcr),
            (T("PDF OCR", "PDF-Texterkennung"), Enabled(stored.PdfOcr), Enabled(current.PdfOcr), () => current.PdfOcr = stored.PdfOcr),
            (T("OCR method", "OCR-Methode"), Method(stored.OcrMethod), Method(current.OcrMethod), () => current.OcrMethod = stored.OcrMethod),
            (T("OCR languages", "OCR-Sprachen"), stored.OcrLanguages, current.OcrLanguages, () => current.OcrLanguages = stored.OcrLanguages),
            (T("PDF text order", "PDF-Textreihenfolge"), Order(stored.PdfLayout), Order(current.PdfLayout), () => current.PdfLayout = stored.PdfLayout),
            (T("Remove repeated headers and footers", "Wiederkehrende Kopf- und Fußzeilen entfernen"),
                YesNo(stored.RemoveHeaders), YesNo(current.RemoveHeaders), () => current.RemoveHeaders = stored.RemoveHeaders),
            (T("Join PDF word breaks", "PDF-Worttrennungen verbinden"), YesNo(stored.Dehyphenate), YesNo(current.Dehyphenate), () => current.Dehyphenate = stored.Dehyphenate),
            (T("Include presentation notes", "Vortragsnotizen übernehmen"), YesNo(stored.IncludeNotes), YesNo(current.IncludeNotes), () => current.IncludeNotes = stored.IncludeNotes),
            (T("Record source locations", "Quellpositionen erfassen"), YesNo(stored.SourceMap), YesNo(current.SourceMap), () => current.SourceMap = stored.SourceMap),
            (T("Write conversion report", "Konvertierungsbericht schreiben"), YesNo(stored.Report), YesNo(current.Report), () => current.Report = stored.Report),
            (T("Add metadata block", "Metadatenblock hinzufügen"), YesNo(stored.Frontmatter), YesNo(current.Frontmatter), () => current.Frontmatter = stored.Frontmatter),
            (T("Output", "Ausgabe"), Output(stored.Textbundle), Output(current.Textbundle), () => current.Textbundle = stored.Textbundle),
        ];
        var panel = new DockPanel { Margin = new Thickness(18) };
        var dialog = Dialog(T("Compare Profile", "Profil vergleichen"), 620, 420, panel);
        dialog.Owner = owner;
        AutomationProperties.SetAutomationId(dialog, "profileComparisonWindow");
        var close = ActionButton(T("Done", "Fertig"), dialog.Close, "closeProfileComparison");
        close.IsCancel = true;
        close.HorizontalAlignment = HorizontalAlignment.Right;
        DockPanel.SetDock(close, Dock.Bottom);
        panel.Children.Add(close);
        var rows = new StackPanel();
        panel.Children.Add(new ScrollViewer { Content = rows, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        rows.Children.Add(Text(profile.Name, size: 15, weight: FontWeights.SemiBold));
        var differences = values.Where(value => value.Saved != value.Current).ToArray();
        if (differences.Length == 0)
            AddSpaced(rows, Text(T("Saved conversion options match current settings.",
                "Die gespeicherten Konvertierungsoptionen entsprechen den aktuellen Einstellungen.")));
        foreach (var difference in differences)
        {
            string saved = difference.Saved.Length == 0 ? T("Automatic", "Automatisch") : difference.Saved;
            string changed = difference.Current.Length == 0 ? T("Automatic", "Automatisch") : difference.Current;
            AddSpaced(rows, Text(difference.Label, weight: FontWeights.SemiBold));
            var row = new DockPanel();
            var value = Text(T($"Saved: {saved} · Current: {changed}", $"Gespeichert: {saved} · Aktuell: {changed}"),
                Appearance.SecondaryKey);
            var apply = ActionButton(T("Use Saved Value", "Wert übernehmen"), () =>
            {
                difference.Apply();
                options.Content = BuildOptions();
                RefreshQuickSettings();
                OptionsChanged();
                value.Text = saved;
                row.Children.RemoveAt(0);
            }, "useProfileValue" + rows.Children.Count,
                T("Apply only this value to the current settings.", "Nur diesen Wert in die aktuellen Einstellungen übernehmen."));
            AutomationProperties.SetName(apply, T($"Use saved value for {difference.Label}",
                $"Gespeicherten Wert für {difference.Label} übernehmen"));
            DockPanel.SetDock(apply, Dock.Right);
            row.Children.Add(apply);
            row.Children.Add(value);
            AddSpaced(rows, row, 3);
        }
        dialog.ShowDialog();
    }

    private async Task RefreshProfilesAsync()
    {
        try
        {
            var response = await ProfileCliAsync(["--list-profiles"]);
            version = response.Data.String("version") ?? "";
            UpdateVersion();
            profileList = response.Data.Array("profiles")
                .Where(entry => entry.String("name") != null)
                .Select(entry => new ProfileEntry(entry.String("name")!, entry.String("scope") ?? "portable", default))
                .ToArray();
            profileLoadError = null;
        }
        catch (Exception error) when (IsOperationError(error))
        {
            profileLoadError = DescribeError(error);
        }
        BuildProfileRow();
    }

    private async Task ChangeProfileAsync(string name, Window? owner = null)
    {
        if (!CanOpen || name == "\0")
            return;
        if (name.Length == 0)
        {
            ForgetProfile();
            return;
        }
        if (HasUnsavedProfileChanges
            && MessageBox.Show(owner ?? this, T("Replace unsaved settings with the saved profile?",
                "Ungespeicherte Einstellungen durch das gespeicherte Profil ersetzen?"),
                Title, MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes)
        {
            BuildProfileRow();
            return;
        }
        inspecting = true;
        RefreshEnablement();
        try
        {
            var profile = await ReadProfileAsync(name, owner ?? this);
            if (profile == null)
                return;
            if (profile.Local && !ConfirmLocalProfile(profile.Data, owner ?? this))
                return;
            var optionsData = profile.Data.Field("options");
            if (optionsData.ValueKind != JsonValueKind.Object)
                throw new InvalidDataException(T("The profile does not contain conversion settings.",
                    "Das Profil enthält keine Konvertierungseinstellungen."));
            AdoptProfileDestination(profile);
            selectedProfile = profile;
            unresolvedProfile = null;
            Options.ApplyProfile(optionsData);
            loadedProfileOptions = Options with { };
            options.Content = BuildOptions();
            RefreshQuickSettings();
            OptionsChanged();
        }
        catch (Exception error) when (IsOperationError(error))
        {
            ShowError(DescribeError(error));
        }
        finally
        {
            inspecting = false;
            BuildProfileRow();
            RefreshEnablement();
        }
    }

    private string? previousProfileDestination;

    private void AdoptProfileDestination(ProfileEntry profile)
    {
        if (profile.OutputDirectory == null)
        {
            ReleaseProfileDestination();
            return;
        }
        if ((selectedProfile?.OutputDirectory == null && unresolvedProfile == null) || Options.Destination != null)
            previousProfileDestination = Options.Destination;
        Options.Destination = null;
    }

    private void ReleaseProfileDestination()
    {
        if ((selectedProfile?.OutputDirectory != null || unresolvedProfile != null) && Options.Destination == null)
            Options.Destination = previousProfileDestination;
        previousProfileDestination = null;
    }

    private async Task<ProfileEntry?> ReadProfileAsync(string name, Window owner, bool localDisplayApproved = false,
        bool copiedLocal = false)
    {
        bool expectedLocal = copiedLocal || profileList.FirstOrDefault(entry => entry.Name == name)?.Local == true;
        if (expectedLocal && !localDisplayApproved && MessageBox.Show(owner,
            T("Show this profile’s stored local paths?", "Gespeicherte lokale Pfade dieses Profils anzeigen?"),
            Title, MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes)
            return null;
        var args = new List<string> { "--show-profile", name };
        if (expectedLocal)
            args.Add("--profile-local");
        var response = await ProfileCliAsync(args);
        var profile = response.Data.Field("profile");
        if (profile.ValueKind != JsonValueKind.Object || profile.String("name") is not { } foundName)
            throw new InvalidDataException(T("The profile could not be read.", "Das Profil konnte nicht gelesen werden."));
        bool local = profile.Field("localTargets").ValueKind == JsonValueKind.Object;
        bool bound = profile.Field("documentBinding").ValueKind == JsonValueKind.Object;
        var scope = local ? bound ? "localDocumentBound" : "local" : bound ? "documentBound" : "portable";
        return new ProfileEntry(foundName, scope, profile);
    }

    private async Task<CliResponse> ProfileCliAsync(IEnumerable<string> args, CancellationToken cancellationToken = default)
    {
        var response = await Cli.RunAsync(new[] { "--json", "--profiles-directory", Preferences.ProfilesDirectory }
            .Concat(args), cancellationToken);
        if (!response.Ok)
            throw new InvalidOperationException(response.Error.Length > 0 ? response.Error
                : T($"Profile operation ended with status {response.ExitCode}.", $"Profilvorgang endete mit Status {response.ExitCode}."));
        return response;
    }

    private bool ConfirmLocalProfile(JsonElement profile, Window owner)
    {
        var local = profile.Field("localTargets");
        if (local.ValueKind != JsonValueKind.Object)
            return true;
        var paths = new[] { local.String("outputDirectory"), local.String("pandocExecutable") }.OfType<string>().ToArray();
        if (paths.Length == 0 || paths.Any(path => !Path.IsPathFullyQualified(path)
            || path.StartsWith(@"\\", StringComparison.Ordinal) || path.StartsWith("//", StringComparison.Ordinal)))
        {
            MessageBox.Show(owner, T("The profile contains a path outside this computer or a path that Windows cannot use.",
                "Das Profil enthält einen Pfad außerhalb dieses Computers oder einen unter Windows ungültigen Pfad."),
                Title, MessageBoxButton.OK, MessageBoxImage.Error);
            return false;
        }
        string output = local.String("outputDirectory") is { } outputPath
            ? Environment.NewLine + T("Output folder", "Ausgabeordner") + " · " + outputPath : "";
        string executable = local.String("pandocExecutable") is { } executablePath
            ? Environment.NewLine + T("Pandoc executable", "Pandoc-Programm") + " · " + executablePath : "";
        return MessageBox.Show(owner, T("Allow these local profile paths? Choose Yes only if you trust the paths and the program.",
            "Diese lokalen Profilpfade zulassen? Wähle Ja, wenn du den Pfaden und dem Programm vertraust.")
            + Environment.NewLine + output + executable, Title, MessageBoxButton.YesNo, MessageBoxImage.Warning) == MessageBoxResult.Yes;
    }

    private async Task ManageProfilesAsync()
    {
        if (!CanOpen)
            return;
        await RefreshProfilesAsync();
        if (!CanOpen)
            return;
        var panel = new DockPanel { Margin = new Thickness(20) };
        var title = T("Manage Profiles", "Profile verwalten");
        var dialog = Dialog(title, 600, 520, panel);
        dialog.Background = DialogAppearance.Background;
        AutomationProperties.SetAutomationId(dialog, "profilesWindow");
        var close = DialogAppearance.Compact(ActionButton(T("Done", "Fertig"), () => dialog.Close()));
        close.IsCancel = true;
        close.HorizontalAlignment = HorizontalAlignment.Right;
        DockPanel.SetDock(close, Dock.Bottom);
        panel.Children.Add(close);
        var heading = Text(title, weight: FontWeights.SemiBold);
        heading.Margin = new Thickness(0, 0, 0, 16);
        DockPanel.SetDock(heading, Dock.Top);
        panel.Children.Add(heading);
        var body = new StackPanel();
        panel.Children.Add(new ScrollViewer { Content = body, Focusable = false,
            BorderThickness = new Thickness(0), Padding = new Thickness(0),
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        var list = CompactPicker(new ComboBox { DisplayMemberPath = nameof(ProfileEntry.Name) });
        AutomationProperties.SetName(list, T("Saved profiles", "Gespeicherte Profile"));
        AutomationProperties.SetAutomationId(list, "savedProfiles");
        var row = new DockPanel();
        row.Children.Add(new Label { Content = T("Profile", "Profil"), Target = list,
            Padding = new Thickness(0, 0, 8, 0), VerticalAlignment = VerticalAlignment.Center });
        row.Children.Add(list);
        body.Children.Add(row);
        var details = new StackPanel();
        AddSpaced(body, details, 15);
        var chosenName = Text("", weight: FontWeights.Medium);
        details.Children.Add(chosenName);
        var scope = Text("", Appearance.SecondaryKey, 11);
        AddSpaced(details, scope, 14);
        var state = Text("", Appearance.SecondaryKey, 12);
        AutomationProperties.SetLiveSetting(state, AutomationLiveSetting.Polite);
        Button Command(string caption, string id, string? help = null)
            => DialogAppearance.Compact(ActionButton(caption, () => { }, id, help));
        void AddButtons(Panel parent, params Button[] buttons)
        {
            var line = new WrapPanel();
            foreach (var button in buttons)
            {
                button.Margin = new Thickness(0, 0, 8, 2);
                line.Children.Add(button);
            }
            AddSpaced(parent, line, 14);
        }
        var replace = Command(T("Update Profile", "Profil aktualisieren"), "profileUpdate",
            T("Replaces the selected profile’s options with the current settings.",
                "Übernimmt die aktuellen Einstellungen in das ausgewählte Profil."));
        var reload = Command(T("Reload Profile", "Profil neu laden"), "profileReload");
        var compare = Command(T("Compare with Current…", "Mit aktuellen Einstellungen vergleichen…"), "profileCompare");
        var remove = Command(T("Delete…", "Löschen…"), "profileDelete");
        var unbind = Command(T("Use Current Settings Without Binding", "Aktuelle Einstellungen ohne Bindung verwenden"),
            "clearProfileBinding", T("Leaves the saved profile unchanged.", "Das gespeicherte Profil bleibt unverändert."));
        AddButtons(details, replace, reload, compare, remove, unbind);
        AddSpaced(body, DialogAppearance.Divider(), 14);
        var placeholder = T("New profile name", "Neuer Profilname");
        var nameBox = Entry("", "newProfileName", placeholder);
        nameBox.MinHeight = nameBox.Height = 22;
        nameBox.Padding = new Thickness(7, 0, 7, 0);
        nameBox.VerticalContentAlignment = VerticalAlignment.Center;
        AutomationProperties.SetName(nameBox, placeholder);
        var hint = Text(placeholder, Appearance.SecondaryKey);
        hint.Margin = new Thickness(8, 0, 0, 0);
        hint.IsHitTestVisible = false;
        var field = new Grid();
        field.Children.Add(nameBox);
        field.Children.Add(hint);
        AddSpaced(body, field, 16);
        var create = Command(T("Save New Profile", "Neues Profil speichern"), "profileCreate");
        var duplicate = Command(T("Duplicate Profile", "Profil duplizieren"), "profileDuplicate");
        AddButtons(body, create, duplicate);
        AddSpaced(body, Text(T("New profiles save reusable options. Destination and batch parallelism remain separate. Duplicates and updates retain existing document bindings and local paths.",
            "Neue Profile speichern wiederverwendbare Optionen. Zielordner und parallele Aufträge bleiben getrennt. Duplikate und Aktualisierungen behalten vorhandene Dokumentbindungen und lokale Pfade."), Appearance.SecondaryKey, 11), 14);
        AddSpaced(body, DialogAppearance.Divider(), 14);
        var examples = Command(T("Add Example Profile", "Beispielprofil hinzufügen"), "profileExamples");
        var sampleLabel = (string)examples.Content;
        AutomationProperties.SetName(examples, sampleLabel);
        examples.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        var sampleContent = new DockPanel();
        var arrow = Glyph("\uE70D", 10, "PmtText");
        DockPanel.SetDock(arrow, Dock.Right);
        sampleContent.Children.Add(arrow);
        sampleContent.Children.Add(Text(sampleLabel));
        examples.Content = sampleContent;
        AddSpaced(body, examples, 15);
        AddSpaced(body, Text(T("Structured OCR uses local language models and may fall back to plain text.",
            "Strukturierte OCR nutzt lokale Sprachmodelle und kann auf einfachen Text zurückfallen."), Appearance.SecondaryKey, 11), 14);
        var refresh = Command(T("Refresh Profiles", "Profile neu einlesen"), "profileRefresh");
        var import = Command(T("Import…", "Importieren…"), "profileImport");
        var export = Command(T("Export…", "Exportieren…"), "profileExport");
        AddButtons(body, refresh, import, export);
        AddSpaced(body, state);

        void RefreshList(string? selectedName = null)
        {
            list.ItemsSource = profileList;
            list.SelectedItem = profileList.FirstOrDefault(entry => entry.Name == selectedName);
        }

        bool busy = false;
        void EnableButtons()
        {
            var entry = list.SelectedItem as ProfileEntry;
            body.IsEnabled = close.IsEnabled = !busy;
            details.Visibility = entry == null ? Visibility.Collapsed : Visibility.Visible;
            export.IsEnabled = remove.IsEnabled = reload.IsEnabled = compare.IsEnabled = entry != null;
            replace.IsEnabled = HasUnsavedProfileChanges && entry?.Name == selectedProfile?.Name;
            create.IsEnabled = !string.IsNullOrWhiteSpace(nameBox.Text);
            duplicate.IsEnabled = create.IsEnabled && entry != null;
            hint.Visibility = nameBox.Text.Length == 0 ? Visibility.Visible : Visibility.Hidden;
            unbind.Visibility = selectedProfile?.Bound == true && entry?.Name == selectedProfile.Name
                ? Visibility.Visible : Visibility.Collapsed;
            chosenName.Text = entry?.Name ?? "";
            scope.Text = entry?.Scope switch
            {
                "localDocumentBound" => T("Local paths and document binding", "Lokale Pfade und Dokumentbindung"),
                "local" => T("Local paths", "Lokale Pfade"),
                "documentBound" => T("Options bound to one document", "An ein Dokument gebundene Optionen"),
                _ => T("Reusable options", "Wiederverwendbare Optionen"),
            };
        }
        list.SelectionChanged += (_, _) => EnableButtons();
        nameBox.TextChanged += (_, _) => EnableButtons();
        RefreshList(selectedProfile?.Name);
        dialog.Closing += (_, e) => { if (busy) e.Cancel = true; };
        EnableButtons();

        async Task Perform(Func<Task> action, string? chosen = null, Func<string?>? importedName = null)
        {
            busy = true;
            EnableButtons();
            try
            {
                Announce(state, "");
                await action();
                await RefreshProfilesAsync();
                RefreshList(importedName?.Invoke() ?? chosen);
                if (profileLoadError != null)
                    Announce(state, profileLoadError);
            }
            catch (Exception error) when (IsOperationError(error))
            {
                Announce(state, DescribeError(error));
            }
            finally
            {
                busy = false;
                EnableButtons();
            }
        }

        refresh.Click += async (_, _) => await Perform(() => Task.CompletedTask, (list.SelectedItem as ProfileEntry)?.Name);
        reload.Click += async (_, _) =>
        {
            if (list.SelectedItem is ProfileEntry entry)
                await Perform(() => ChangeProfileAsync(entry.Name, dialog), entry.Name);
        };
        compare.Click += async (_, _) =>
        {
            if (list.SelectedItem is ProfileEntry entry)
                await Perform(async () =>
                {
                    if (await ReadProfileAsync(entry.Name, dialog) is { } stored)
                        CompareProfile(stored, dialog);
                }, entry.Name);
        };
        unbind.Click += async (_, _) => await Perform(() => ChangeProfileAsync("", dialog));
        var exampleMenu = new ContextMenu { PlacementTarget = examples,
            Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        foreach (bool scans in new[] { true, false })
        {
            var item = new MenuItem { Header = scans ? T("Local scans", "Lokale Scans") : T("Document review", "Dokumentprüfung") };
            AutomationProperties.SetAutomationId(item, scans ? "exampleScans" : "exampleReview");
            item.Click += async (_, _) =>
            {
                string name = T("Example — ", "Beispiel — ") + item.Header;
                var args = new List<string> { "--save-profile", name, "--report", "--source-map" };
                if (scans)
                    args.AddRange(["--pdf-ocr", "always", "--ocr-method", "structured"]);
                else
                    args.AddRange(["--textbundle", "--docx-changes", "mark"]);
                await Perform(() => ProfileCliAsync(args), name);
            };
            exampleMenu.Items.Add(item);
        }
        examples.Click += (_, _) => exampleMenu.IsOpen = true;
        create.Click += async (_, _) =>
        {
            var name = nameBox.Text.Trim().Normalize();
            await Perform(async () =>
            {
                await SaveProfileAsync(name, null, null);
                nameBox.Clear();
            }, name);
        };
        duplicate.Click += async (_, _) =>
        {
            if (list.SelectedItem is not ProfileEntry entry)
                return;
            var name = nameBox.Text.Trim().Normalize();
            await Perform(async () =>
            {
                var current = selectedProfile?.Name == entry.Name ? selectedProfile : await ReadProfileAsync(entry.Name, dialog);
                if (current == null || current.Local && !ConfirmLocalProfile(current.Data, dialog))
                    return;
                await SaveProfileAsync(name, null, null, current, duplicate: true);
                nameBox.Clear();
            }, name);
        };
        replace.Click += async (_, _) =>
        {
            if (list.SelectedItem is not ProfileEntry entry || selectedProfile is not { } current || current.Name != entry.Name ||
                !HasUnsavedProfileChanges)
                return;
            await Perform(async () =>
            {
                if (current.Local && !ConfirmLocalProfile(current.Data, dialog))
                    return;
                await SaveProfileAsync(entry.Name, null, null, current);
            }, entry.Name);
        };
        import.Click += async (_, _) =>
        {
            var picker = new OpenFileDialog { Filter = "JSON|*.json", Title = T("Import Profile", "Profil importieren") };
            if (picker.ShowDialog(dialog) != true)
                return;
            string? importedName = null;
            await Perform(async () =>
            {
                using var stream = File.OpenRead(picker.FileName);
                if (stream.Length > 262_144)
                    throw new InvalidDataException(T("A profile must be no larger than 256 KiB.",
                        "Ein Profil darf höchstens 256 KiB groß sein."));
                using var imported = await JsonDocument.ParseAsync(stream);
                if (!ConfirmLocalProfile(imported.RootElement, dialog))
                    return;
                var args = new List<string> { "--import-profile", picker.FileName };
                if (imported.RootElement.Field("localTargets").ValueKind == JsonValueKind.Object)
                    args.Add("--profile-local");
                // Die CLI bekommt genau die geprüften Bytes, auch wenn die Quelldatei inzwischen ersetzt wurde.
                using var snapshot = new ProfileSnapshot(imported.RootElement);
                args[1] = snapshot.FileName;
                await ProfileCliAsync(args);
                importedName = imported.RootElement.String("name");
            }, importedName: () => importedName);
        };
        export.Click += async (_, _) =>
        {
            if (list.SelectedItem is not ProfileEntry entry)
                return;
            var picker = new SaveFileDialog { FileName = entry.Name, Filter = "JSON|*.json", OverwritePrompt = false };
            if (picker.ShowDialog(dialog) != true)
                return;
            await Perform(async () =>
            {
                var profile = await ReadProfileAsync(entry.Name, dialog);
                if (profile == null)
                    return;
                if (profile.Local && !ConfirmLocalProfile(profile.Data, dialog))
                    return;
                using var snapshot = new ProfileSnapshot(profile.Data);
                var args = new List<string> { "--profile", profile.Name, "--export-profile", picker.FileName,
                    "--expected-profile", snapshot.FileName };
                if (profile.Local)
                    args.Add("--profile-local");
                await ProfileCliAsync(args);
            }, entry.Name);
        };
        remove.Click += async (_, _) =>
        {
            if (list.SelectedItem is not ProfileEntry entry)
                return;
            await Perform(async () =>
            {
                var profile = selectedProfile?.Name == entry.Name ? selectedProfile : await ReadProfileAsync(entry.Name, dialog);
                if (profile == null)
                    return;
                if (MessageBox.Show(dialog, T($"Delete profile “{profile.Name}”?", $"Profil „{profile.Name}“ löschen?"),
                    Title, MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes)
                    return;
                using var snapshot = new ProfileSnapshot(profile.Data);
                var arguments = new List<string> { "--delete-profile", profile.Name, "--expected-profile", snapshot.FileName };
                if (profile.Local)
                    arguments.Add("--profile-local");
                await ProfileCliAsync(arguments);
                if (selectedProfile?.Name == profile.Name || unresolvedProfile == profile.Name)
                    ForgetProfile();
            });
        };
        dialog.ShowDialog();
    }

    private async Task SaveProfileAsync(string name, string? source, ContentSelection? selection, ProfileEntry? replacing = null, bool duplicate = false)
    {
        using var snapshot = replacing == null ? null : new ProfileSnapshot(replacing.Data);
        using var expected = selection is { SourceIdentity.ValueKind: JsonValueKind.Object }
            ? new ProfileSnapshot(selection.SourceIdentity) : null;
        var args = new List<string> { "--save-profile", name };
        if (source != null && selection != null)
        {
            if (expected == null)
                throw new InvalidDataException(T("Read the document again.", "Lies das Dokument erneut."));
            args.AddRange(["--profile-source", source, "--expected-source", expected.FileName]);
        }
        if (replacing != null)
        {
            args.AddRange([duplicate ? "--expected-profile" : "--replace-profile", snapshot!.FileName, "--profile", replacing.Name]);
            if (replacing.Local)
                args.Add("--profile-local");
        }
        args.AddRange(Options.Arguments(selection, profileOperation: true));
        await ProfileCliAsync(args);
        // Ein im Auswahldialog gespeichertes Dokumentprofil bleibt dort.
        // Im Profilfenster dagegen wird das gespeicherte Profil sofort aktiv.
        if (source != null)
            return;
        var saved = await ReadProfileAsync(name, this, localDisplayApproved: true,
            copiedLocal: duplicate && replacing?.Local == true);
        // Zwischen Speichern und Lesen darf ein ausgetauschtes Profil keine
        // ungeprüften lokalen Ziele oder Dokumentbindungen einschleusen.
        if (saved == null || saved.Name != name ||
            !SameBinding(saved.Data, "localTargets") || !SameBinding(saved.Data, "documentBinding"))
            throw new InvalidDataException(T("The saved profile changed. Reload it before use.",
                "Das gespeicherte Profil wurde geändert. Lade es vor der Verwendung neu."));
        if (replacing == null || selectedProfile?.Name != replacing.Name)
            AdoptProfileDestination(saved);
        selectedProfile = saved;
        unresolvedProfile = null;
        loadedProfileOptions = Options.AcceptSavedProfile(saved.Data.Field("options"));
        options.Content = BuildOptions();
        RefreshQuickSettings();
        OptionsChanged();

        bool SameBinding(JsonElement data, string field)
        {
            var before = (replacing?.Data ?? default).Field(field);
            var after = data.Field(field);
            return before.ValueKind == after.ValueKind &&
                (before.ValueKind == JsonValueKind.Undefined || JsonElement.DeepEquals(before, after));
        }
    }

    private static bool IsOperationError(Exception error) => CliBridge.IsOperationError(error);

    internal sealed class ProfileSnapshot : IDisposable
    {
        internal string FileName { get; }

        internal ProfileSnapshot(JsonElement profile)
        {
            FileName = Path.Combine(Preferences.SettingsDirectory, $"profile-{Guid.NewGuid():N}.json");
            Directory.CreateDirectory(Preferences.SettingsDirectory);
            try
            {
                using var stream = new FileStream(FileName, FileMode.CreateNew, FileAccess.Write, FileShare.None);
                // Lokale JSON-Datei für die CLI. Unicode-Escapes könnten große
                // gültige Masken über die Größenbeschränkung wachsen lassen.
                using var writer = new Utf8JsonWriter(stream, new JsonWriterOptions {
                    Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping
                });
                profile.WriteTo(writer);
            }
            catch
            {
                Dispose();
                throw;
            }
        }

        public void Dispose()
        {
            try { File.Delete(FileName); }
            catch (IOException error) { System.Diagnostics.Trace.TraceWarning(error.Message); }
            catch (UnauthorizedAccessException error) { System.Diagnostics.Trace.TraceWarning(error.Message); }
        }
    }
}
