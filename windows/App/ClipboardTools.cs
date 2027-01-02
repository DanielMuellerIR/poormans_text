using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using Microsoft.Win32;

namespace PoorMansText;

public sealed partial class MainWindow
{
    private sealed record ClipboardOptions(string[] Arguments, bool Textbundle, string? PreferredFolder);

    private sealed record ClipboardDraft(
        ClipboardSnapshot Source, ClipboardOptions Options, ClipboardDirectory Directory, ConversionItem Result)
        : IDisposable
    {
        public void Dispose() => Directory.Dispose();
    }

    private ClipboardDraft? clipboardDraft;
    private ConversionItem? clipboardSaved;
    private bool clipboardHandlersInstalled;

    partial void AddClipboardTools(StackPanel panel)
    {
        var paste = AsyncButton(T("Paste Formatted Text or Image", "Formatierten Text oder Bild einfügen"), PasteClipboardAsync,
            "pasteTextOrImage", T("Convert a clipboard selection and open a temporary draft.",
                "Eine Auswahl aus der Zwischenablage umwandeln und als Entwurf öffnen."));
        var literalPaste = AsyncButton(T("Paste Plain Text", "Klartext einfügen"), PasteLiteralClipboardAsync,
            "pasteLiteralText", T("Copies text literally, including Markdown punctuation and links.",
                "Übernimmt Text wörtlich, auch Markdown-Zeichen und Links."));
        var actions = CenterRow(paste, literalPaste);
        if (clipboardDraft != null)
            actions.Children.Add(ActionButton(T("Open Clipboard Draft", "Zwischenablage-Entwurf öffnen"),
                ShowClipboardDraft, "openClipboardDraft"));
        if (clipboardSaved is { } saved)
        {
            var reveal = RevealButton(() => saved);
            reveal.IsDefault = false;
            actions.Children.Add(reveal);
        }
        panel.Children.Add(actions);
    }

    partial void AddClipboardMenu(Menu menu)
    {
        var edit = new MenuItem { Header = T("_Edit", "_Bearbeiten") };
        var paste = MenuAction(T("_Paste", "_Einfügen"), T("Ctrl+V", "Strg+V"), PasteFromEditMenuAsync);
        AutomationProperties.SetAutomationId(paste, "editPaste");
        var import = MenuAction(T("Paste _Text or Image", "_Text oder Bild einfügen"), "", PasteClipboardAsync);
        var openDraft = MenuAction(T("Open Clipboard Draft", "Zwischenablage-Entwurf öffnen"), "", () =>
        {
            ShowClipboardDraft();
            return Task.CompletedTask;
        });
        edit.Items.Add(paste);
        edit.Items.Add(import);
        var literalImport = MenuAction(T("Paste _Plain Text", "_Klartext einfügen"), "", PasteLiteralClipboardAsync);
        edit.Items.Add(literalImport);
        edit.Items.Add(openDraft);
        edit.SubmenuOpened += (_, _) =>
        {
            paste.IsEnabled = FocusedPasteTarget() != null || CanOpen;
            import.IsEnabled = literalImport.IsEnabled = CanOpen;
            openDraft.IsEnabled = CanOpen && clipboardDraft != null;
        };
        menu.Items.Add(edit);

        if (!clipboardHandlersInstalled)
        {
            clipboardHandlersInstalled = true;
            PreviewKeyDown += ClipboardShortcut;
            Closed += (_, _) => DiscardClipboardDraft();
        }
    }

    partial void DiscardClipboardDraft()
    {
        clipboardDraft?.Dispose();
        clipboardDraft = null;
        clipboardSaved = null;
    }

    private IInputElement? FocusedPasteTarget()
    {
        static bool Editable(IInputElement? control) => control is TextBoxBase { IsReadOnly: false }
            or PasswordBox or ComboBox { IsEditable: true, IsReadOnly: false };
        var focused = Keyboard.FocusedElement;
        if (Editable(focused))
            return focused;
        // Menüs behalten den logischen Fokus des Hauptfensters.
        if (focused is MenuItem or Menu)
        {
            var previous = FocusManager.GetFocusedElement(this);
            if (Editable(previous))
                return previous;
        }
        return null;
    }

    private async void ClipboardShortcut(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.V || Keyboard.Modifiers != ModifierKeys.Control || FocusedPasteTarget() != null)
            return;
        e.Handled = true;
        await PasteClipboardAsync();
    }

    private async Task PasteFromEditMenuAsync()
    {
        if (FocusedPasteTarget() is { } target)
        {
            if (ApplicationCommands.Paste.CanExecute(null, target))
                ApplicationCommands.Paste.Execute(null, target);
            return;
        }
        await PasteClipboardAsync();
    }

    private ClipboardOptions CaptureClipboardOptions()
    {
        if (unresolvedProfile != null)
            throw new InvalidOperationException(UnresolvedProfileMessage);
        if (selectedProfile is { Bound: true })
            throw new InvalidOperationException(T("A document-bound profile cannot be used for clipboard content. Choose Current settings.",
                "Ein dokumentgebundenes Profil kann nicht für Zwischenablage-Inhalte verwendet werden. Wähle Aktuelle Einstellungen."));
        var frozen = Options with { };
        var arguments = frozen.Arguments().ToList();
        if (selectedProfile?.Data.Field("localTargets").String("pandocExecutable") is { Length: > 0 } pandoc)
            arguments.AddRange(["--pandoc", pandoc]);
        return new ClipboardOptions(arguments.ToArray(), frozen.Textbundle, frozen.Destination);
    }

    private Task PasteClipboardAsync() => ConvertClipboardDraftAsync(literal: false);

    private Task PasteLiteralClipboardAsync() => ConvertClipboardDraftAsync(literal: true);

    private async Task ConvertClipboardDraftAsync(bool literal)
    {
        if (!CanOpen)
            return;
        ClipboardOptions frozen;
        try { frozen = CaptureClipboardOptions(); }
        catch (Exception error) when (IsClipboardOperationError(error))
        {
            ShowError(DescribeError(error));
            return;
        }

        ClipboardDirectory? temporaryResult = null;
        string? failure = null;
        ClipboardDraft? prepared = null;
        SwitchWorkspace(false);
        ShowDropPanel();
        using var run = BeginClipboardRun(
            dropContent, T("Converting Clipboard…", "Zwischenablage wird umgewandelt…"),
            T("Reading clipboard…", "Zwischenablage wird gelesen…"));
        try
        {
            var source = await ClipboardSnapshot.ReadAsync(run.Token, literal);
            run.Token.ThrowIfCancellationRequested();
            temporaryResult = new ClipboardDirectory();
            string output = Path.Combine(temporaryResult.Path, OutputName(source.FileName, frozen.Textbundle));
            var item = await ConvertClipboardAsync(source, frozen, output, run);
            run.Token.ThrowIfCancellationRequested();
            prepared = new ClipboardDraft(source, frozen, temporaryResult, item);
            temporaryResult = null;
        }
        catch (OperationCanceledException)
        {
            failure = T("Clipboard conversion cancelled.", "Umwandlung der Zwischenablage abgebrochen.");
        }
        catch (ClipboardReadException error) { failure = DescribeClipboardProblem(error.Problem); }
        catch (TimeoutException) { failure = T("The clipboard source did not respond.", "Die Quelle der Zwischenablage antwortet nicht."); }
        catch (Exception error) when (IsClipboardOperationError(error))
        {
            failure = DescribeError(error);
        }
        finally
        {
            temporaryResult?.Dispose();
            FinishClipboardRun();
        }

        if (closing)
        {
            prepared?.Dispose();
            Close();
            return;
        }
        if (prepared != null)
        {
            DiscardClipboardDraft();
            clipboardDraft = prepared;
            Reset();
            ShowClipboardDraft();
        }
        else
        {
            RenderState();
            if (failure != null)
            {
                ShowError(failure);
            }
        }
    }

    private CancellationTokenSource BeginClipboardRun(StackPanel panel, string title, string initialStatus)
    {
        var run = new CancellationTokenSource();
        activeRun = run;
        panel.Children.Clear();
        AddSpaced(panel, Heading(title));
        progressBar = new ProgressBar
        {
            IsIndeterminate = true, Height = 5, MaxWidth = 320,
            HorizontalAlignment = HorizontalAlignment.Stretch, Minimum = 0, Maximum = 1,
        };
        AutomationProperties.SetName(progressBar, T("Conversion progress", "Fortschritt der Umwandlung"));
        AddSpaced(panel, progressBar);
        status = CenterText(initialStatus, Appearance.SecondaryKey);
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        AddSpaced(panel, status);
        cancelButton = ActionButton(T("Cancel Conversion", "Umwandlung abbrechen"), CancelRun,
            "cancelClipboardConversion");
        AddSpaced(panel, CenterRow(cancelButton));
        cancelButton.Focus();
        RefreshEnablement();
        return run;
    }

    private void FinishClipboardRun()
    {
        activeRun = null;
        progressBar = null;
        status = null;
        cancelButton = null;
        RefreshEnablement();
    }

    private async Task<ConversionItem> ConvertClipboardAsync(
        ClipboardSnapshot source, ClipboardOptions frozen, string output, CancellationTokenSource run)
    {
        using var temporarySource = new ClipboardDirectory();
        string input = await source.MaterializeAsync(temporarySource, run.Token);
        var arguments = new List<string> { "--json", "--progress" };
        arguments.AddRange(frozen.Arguments);
        if (source.IsLiteralText)
            arguments.Add("--literal-text");
        arguments.AddRange(["--output", output, "--", input]);
        var response = await Cli.RunAsync(arguments, run.Token, new Progress<string>(line =>
        {
            if (activeRun == run && !run.IsCancellationRequested)
                UpdateProgress(ConversionProgress.Parse(line));
        }));
        if (response.Cancelled && !(response.ExitCode == 0 && response.Data.IsTrue("ok")))
            throw new OperationCanceledException(run.Token);
        var fallback = response.Error.Length > 0 ? response.Error
            : T($"Conversion ended with status {response.ExitCode}.", $"Umwandlung endete mit Status {response.ExitCode}.");
        var result = ConversionItem.Parse(response.Data, input, fallback);
        if (!result.Ok || !string.Equals(Path.GetFullPath(output),
                Path.GetFullPath(result.OutputDirectory!), StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException(result.Error ?? T("The clipboard result is unavailable.",
                "Das Ergebnis der Zwischenablage ist nicht verfügbar."));
        return result;
    }

    private void ShowClipboardDraft()
    {
        if (!CanOpen || clipboardDraft is not { } draft)
            return;
        var panel = new StackPanel { Margin = new Thickness(24) };
        var scroll = new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        var dialog = Dialog(T("Clipboard Draft", "Zwischenablage-Entwurf"), 630, 405, scroll);
        AutomationProperties.SetAutomationId(dialog, "clipboardDraft");
        bool saving = false;
        dialog.Closing += (_, e) =>
        {
            if (saving)
            {
                e.Cancel = true;
                CancelRun();
            }
        };

        void RenderDraft(string message = "")
        {
            panel.Children.Clear();
            AddSpaced(panel, Heading(T("Markdown from the Clipboard", "Markdown aus der Zwischenablage")));
            AddSpaced(panel, CenterText(draft.Source.IsImage
                ? T("Image with Markdown and recognized text when available.",
                    "Bild mit Markdown und erkanntem Text, sofern vorhanden.")
                : draft.Source.IsLiteralText
                    ? T("Plain text copied literally.", "Klartext wurde wörtlich übernommen.")
                    : T("Formatted text with Markdown and any included assets.", "Formatierter Text mit Markdown und enthaltenen Anlagen."),
                Appearance.SecondaryKey));
            var state = Text(message, Appearance.SecondaryKey);
            AutomationProperties.SetLiveSetting(state, AutomationLiveSetting.Polite);
            var preview = ActionButton(T("Preview", "Vorschau"),
                () => ShowPreview(draft.Result, draft.Result.MarkdownFile!, comparison: false, owner: dialog),
                "previewClipboardDraft", T("Review the rendered document or its Markdown source.",
                    "Das dargestellte Dokument oder seinen Markdown-Quelltext prüfen."));
            preview.IsDefault = true;
            var save = AsyncButton(T("Save Markdown and Assets…", "Markdown und Anlagen speichern…"), SaveAsync,
                "saveClipboardDraft", T("Save the captured clipboard content to a new folder.",
                    "Den erfassten Inhalt der Zwischenablage in einem neuen Ordner speichern."));
            var copy = AsyncButton(draft.Source.IsImage
                    ? T("Copy Recognized Text", "Erkannten Text kopieren")
                    : T("Copy Markdown Only", "Nur Markdown kopieren"),
                () => CopyClipboardDraftAsync(draft, state), "copyClipboardDraft",
                T("Copy the draft’s text to the clipboard. Save the draft to keep its assets.",
                    "Den Text des Entwurfs in die Zwischenablage kopieren. Speichere den Entwurf, um seine Anlagen zu behalten."));
            AddSpaced(panel, CenterRow(preview, save, copy));
            AppendWarnings(panel, draft.Result.Warnings);
            AddSpaced(panel, state);
            var discard = ActionButton(T("Discard", "Verwerfen"), () =>
            {
                DiscardClipboardDraft();
                dialog.Close();
            }, "discardClipboardDraft");
            var close = ActionButton(T("Close", "Schließen"), dialog.Close, "closeClipboardDraft");
            close.IsCancel = true;
            AddSpaced(panel, CenterRow(discard, close));
        }

        async Task SaveAsync()
        {
            if (saving)
                return;
            var picker = new OpenFolderDialog { Title = T("Choose an Output Location", "Ausgabeort auswählen") };
            if (draft.Options.PreferredFolder is { Length: > 0 } preferred)
            {
                try
                {
                    ClipboardDirectory.RequireLocalPath(preferred, directory: true);
                    picker.InitialDirectory = preferred;
                }
                catch (Exception error) when (IsClipboardOperationError(error)) { }
            }
            if (picker.ShowDialog(dialog) != true)
                return;
            string? name = AskText(T("Output Folder Name", "Name des Ausgabeordners"),
                T("Name of the new folder", "Name des neuen Ordners"), OutputName(draft.Source.FileName, draft.Options.Textbundle),
                value => value.Length > 0 && value is not ("." or "..") && value == value.TrimEnd(' ', '.')
                    && value.IndexOfAny(Path.GetInvalidFileNameChars()) < 0, dialog);
            if (name == null)
                return;
            if (draft.Options.Textbundle && !name.EndsWith(".textbundle", StringComparison.OrdinalIgnoreCase))
                name += ".textbundle";
            string target = Path.Combine(picker.FolderName, name);
            try
            {
                ClipboardDirectory.RequireLocalPath(picker.FolderName, directory: true);
                if (Path.Exists(target))
                {
                    RenderDraft(T("That output folder already exists. Choose another name.", "Dieser Ausgabeordner existiert bereits. Wähle einen anderen Namen."));
                    return;
                }
            }
            catch (Exception error) when (IsClipboardOperationError(error))
            {
                RenderDraft(DescribeError(error));
                return;
            }

            using var run = BeginClipboardRun(panel, T("Saving Markdown and Assets…", "Markdown und Anlagen werden gespeichert…"),
                T("Preparing conversion…", "Umwandlung wird vorbereitet…"));
            saving = true;
            string? failure = null;
            ConversionItem? saved = null;
            try { saved = await ConvertClipboardAsync(draft.Source, draft.Options, target, run); }
            catch (OperationCanceledException)
            {
                failure = T("Saving cancelled. The draft is still available.", "Speichern abgebrochen. Der Entwurf bleibt verfügbar.");
            }
            catch (Exception error) when (IsClipboardOperationError(error)) { failure = DescribeError(error); }
            finally
            {
                FinishClipboardRun();
                saving = false;
            }
            if (saved == null)
            {
                RenderDraft(failure ?? "");
                return;
            }

            DiscardClipboardDraft();
            clipboardSaved = saved;
            panel.Children.Clear();
            AddSpaced(panel, Heading(T("Markdown and Assets Saved", "Markdown und Anlagen gespeichert")));
            AddSpaced(panel, CenterText(saved.OutputDirectory ?? "", Appearance.SecondaryKey));
            AppendWarnings(panel, saved.Warnings);
            var close = ActionButton(T("Close", "Schließen"), dialog.Close, "closeSavedClipboard");
            close.IsCancel = true;
            AddSpaced(panel, CenterRow(
                ActionButton(T("Preview", "Vorschau"), () => ShowPreview(
                    saved, saved.MarkdownFile!, comparison: false, owner: dialog), "previewSavedClipboard"),
                RevealButton(() => saved), close));
        }

        RenderDraft();
        dialog.ShowDialog();
        RenderState();
    }

    private async Task CopyClipboardDraftAsync(ClipboardDraft draft, TextBlock state)
    {
        try
        {
            string path = draft.Result.MarkdownFile!;
            ClipboardDirectory.RequireLocalPath(path, directory: false);
            await using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete,
                64 * 1024, FileOptions.Asynchronous | FileOptions.SequentialScan);
            if (stream.Length > ClipboardSnapshot.MaximumBytes)
                throw new InvalidDataException(T("The Markdown exceeds the clipboard limit.", "Das Markdown überschreitet die Zwischenablagegrenze."));
            using var reader = new StreamReader(stream, new UTF8Encoding(false, true));
            string text = await reader.ReadToEndAsync();
            if (clipboardDraft != draft || activeRun != null)
                return;
            if (draft.Source.IsImage)
            {
                text = ExtractClipboardOcr(text);
                if (text.Length == 0)
                {
                    Announce(state, T("The image has no recognized text to copy.", "Das Bild enthält keinen erkannten Text zum Kopieren."));
                    return;
                }
            }
            if (string.IsNullOrWhiteSpace(text))
            {
                Announce(state, T("The draft contains no Markdown to copy.", "Der Entwurf enthält kein Markdown zum Kopieren."));
                return;
            }
            Clipboard.SetText(text, TextDataFormat.UnicodeText);
            Announce(state, draft.Source.IsImage
                ? T("Recognized text copied. The image was omitted. Save Markdown and Assets to keep it.",
                    "Erkannter Text kopiert. Das Bild wurde ausgelassen. Speichere Markdown und Anlagen, um es zu behalten.")
                : draft.Result.AssetCount > 0
                    ? T($"Markdown copied. {draft.Result.AssetCount} assets remain in the draft; save them with the Markdown for working links.",
                        $"Markdown kopiert. {draft.Result.AssetCount} Anlagen bleiben im Entwurf. Speichere sie mit dem Markdown, damit die Links funktionieren.")
                    : T("Markdown copied.", "Markdown kopiert."));
        }
        catch (Exception error) when (IsClipboardOperationError(error))
        {
            Announce(state, DescribeError(error));
        }
    }

    private static string ExtractClipboardOcr(string markdown)
    {
        markdown = markdown.Replace("\r\n", "\n", StringComparison.Ordinal);
        const string heading = "\n\n## OCR text\n\n";
        int start = markdown.IndexOf(heading, StringComparison.Ordinal);
        if (start < 0)
            return "";
        return Regex.Replace(markdown[(start + heading.Length)..]
            .Replace("_No text could be extracted from this image frame._", "", StringComparison.Ordinal),
            @"(?m)^### Frame [0-9]+$", "").Trim();
    }

    private string DescribeClipboardProblem(ClipboardProblem problem) => problem switch
    {
        ClipboardProblem.Busy => T("The clipboard is busy. Try again.", "Die Zwischenablage ist belegt. Versuche es erneut."),
        ClipboardProblem.Empty => T("The clipboard is empty.", "Die Zwischenablage ist leer."),
        ClipboardProblem.Multiple => T("Copy one clipboard item at a time.", "Kopiere jeweils einen Eintrag in die Zwischenablage."),
        ClipboardProblem.Changed => T("The clipboard changed while it was being read. Try again.", "Die Zwischenablage hat sich beim Lesen geändert. Versuche es erneut."),
        ClipboardProblem.TooLarge => T("The clipboard representation exceeds 64 MiB.", "Die Zwischenablage enthält mehr als 64 MiB."),
        ClipboardProblem.PlainText => T("The clipboard contains plain text. Choose Paste Plain Text to copy it literally.",
            "Die Zwischenablage enthält Klartext. Wähle Klartext einfügen, um ihn wörtlich zu übernehmen."),
        ClipboardProblem.NoLiteralText => T("The clipboard has no Unicode plain text.",
            "Die Zwischenablage enthält keinen Unicode-Klartext."),
        ClipboardProblem.FlatRtfd => T("The clipboard RTFD package is invalid or uses an unsupported container layout.",
            "Das RTFD-Paket der Zwischenablage ist ungültig oder verwendet einen nicht unterstützten Paketaufbau."),
        ClipboardProblem.Invalid => T("The preferred clipboard representation is invalid.", "Die bevorzugte Darstellung der Zwischenablage ist ungültig."),
        ClipboardProblem.InvalidImage => T("The preferred clipboard image has an invalid format.", "Das bevorzugte Bild der Zwischenablage hat ein ungültiges Format."),
        _ => T("Copy RTF, HTML, or an encoded image. A file path alone does not carry its contents.",
            "Kopiere RTF, HTML oder ein kodiertes Bild. Ein Dateipfad allein enthält keine Dateiinhalte."),
    };

    private static bool IsClipboardOperationError(Exception error) =>
        IsOperationError(error) || error is ExternalException;
}
