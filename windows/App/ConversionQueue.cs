using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace PoorMansText;

public sealed partial class MainWindow
{
    private readonly List<ConversionJob> pendingJobs = [];
    private readonly List<CompletedJob> completedJobs = [];
    private bool processingQueue;
    private bool queuePaused;
    private bool pickingInput;
    private bool CanSubmit => !pickingInput && (CanOpen || processingQueue && activeRun != null && !inspecting && !closing);
    private Button queueButton = null!;
    private Window? queueWindow;
    private Action? updateQueueWindow;

    private sealed record CompletedJob(ConversionJob Job, ConversionItem[] Results, bool Cancelled);
    private sealed record PlannedJob(string[]? Inputs, bool RenameConflicts, JsonElement? Selection = null);
    private sealed record PlanEntry(string Input, string InputID, string Output, string Format, string[] MissingTools,
        bool Conflict, string? SuggestedOutput);

    private bool ValidateJob(ConversionJob job)
    {
        if (unresolvedProfile != null)
        {
            ShowError(UnresolvedProfileMessage);
            return false;
        }
        if (job.Batch && job.Profile?.OutputDirectory != null && job.Options.Destination == null && job.ExactOutput == null)
        {
            ShowError(T("Choose a destination folder before running a batch with this profile.",
                "Wähle für den Stapellauf mit diesem Profil zuerst einen Zielordner."));
            return false;
        }
        return true;
    }

    private async Task DrainQueueAsync()
    {
        if (processingQueue || !CanOpen || queuePaused || pickingInput || queueCloseDecision != null)
            return;
        processingQueue = true;
        try
        {
            while (pendingJobs.Count > 0 && !queuePaused && !closing && !pickingInput && queueCloseDecision == null)
            {
                var job = pendingJobs[0];
                pendingJobs.RemoveAt(0);
                RefreshQueueDisplay();
                var plan = job.Batch && job.ReviewBatch
                    ? await ShowBatchPlanAsync(job) : new PlannedJob(null, false);
                if (queueCloseDecision is { } decision)
                    await decision.Task;
                if (plan == null || closing)
                    continue;
                await RunConversionAsync(job, plan.Inputs, renameConflicts: plan.RenameConflicts, selection: plan.Selection);
                completedJobs.Insert(0, new CompletedJob(job, results, cancelled));
                if (completedJobs.Count > 10)
                    completedJobs.RemoveAt(completedJobs.Count - 1);
                RefreshQueueDisplay();
            }
        }
        finally
        {
            processingQueue = false;
            RefreshQueueDisplay();
        }
    }

    private string QueuePauseCaption => queuePaused ? T("Resume", "Fortsetzen")
        : T("Pause After Current Documents", "Nach laufenden Dokumenten pausieren");

    private async Task ToggleQueuePauseAsync()
    {
        queuePaused = !queuePaused;
        bool sent = batchPause?.Request(queuePaused) == true;
        if (status != null && batchPause != null && activeRun is { IsCancellationRequested: false })
        {
            Announce(status, queuePaused
                ? sent
                    ? T("Pause requested after running documents.", "Pause nach laufenden Dokumenten angefordert.")
                    : T("The queue will pause before the next job.", "Die Warteschlange pausiert vor dem nächsten Auftrag.")
                : T("Resuming conversion…", "Umwandlung wird fortgesetzt…"));
        }
        RefreshQueueDisplay();
        await DrainQueueAsync();
    }

    private void RefreshQueueDisplay()
    {
        if (queueButton == null)
            return;
        string label = queuePaused ? T("Queue paused", "Warteschlange pausiert") : T("Queue", "Warteschlange");
        queueButton.Content = pendingJobs.Count == 0 ? label : $"{label} · {pendingJobs.Count}";
        if (pauseButton != null)
        {
            pauseButton.Content = QueuePauseCaption;
            pauseButton.IsEnabled = activeRun is { IsCancellationRequested: false };
        }
        updateQueueWindow?.Invoke();
    }

    private string JobLabel(ConversionJob job)
    {
        var name = Path.GetFileName(job.Inputs[0]);
        if (name.Length == 0)
            name = job.Inputs[0];
        if (job.Inputs.Length > 1)
            name += $" + {job.Inputs.Length - 1}";
        return name;
    }

    private void ShowQueue()
    {
        if (queueWindow != null)
        {
            queueWindow.Activate();
            return;
        }
        var body = new DockPanel { Margin = new Thickness(18) };
        var dialog = Dialog(T("Conversion queue", "Warteschlange für Umwandlungen"), 600, 440, body);
        AutomationProperties.SetAutomationId(dialog, "conversionQueueWindow");
        queueWindow = dialog;

        var description = Text(T("Jobs use the settings chosen when they were added.",
            "Für jeden Auftrag gelten die Einstellungen vom Zeitpunkt des Einreihens."), Appearance.SecondaryKey);
        DockPanel.SetDock(description, Dock.Top);
        body.Children.Add(description);

        var actions = new WrapPanel { Margin = new Thickness(0, 10, 0, 8) };
        DockPanel.SetDock(actions, Dock.Top);
        body.Children.Add(actions);
        var waiting = new ListBox { MinHeight = 75 };
        AutomationProperties.SetName(waiting, T("Waiting jobs", "Wartende Aufträge"));
        AutomationProperties.SetAutomationId(waiting, "pendingConversionJobs");
        var done = new ListBox { MinHeight = 75 };
        AutomationProperties.SetName(done, T("Last ten finished jobs", "Letzte zehn abgeschlossene Aufträge"));
        AutomationProperties.SetAutomationId(done, "completedConversionJobs");

        var pause = AsyncButton("", ToggleQueuePauseAsync, "pauseConversionQueue");
        void Move(int offset)
        {
            int from = waiting.SelectedIndex;
            int to = from + offset;
            if (from < 0 || to < 0 || to >= pendingJobs.Count)
                return;
            (pendingJobs[from], pendingJobs[to]) = (pendingJobs[to], pendingJobs[from]);
            RefreshQueueDisplay();
            waiting.SelectedIndex = to;
        }
        var up = ActionButton(T("Move Up", "Nach oben"), () => Move(-1), "moveQueueJobUp");
        var down = ActionButton(T("Move Down", "Nach unten"), () => Move(1), "moveQueueJobDown");
        var remove = ActionButton(T("Remove", "Entfernen"), () =>
        {
            if (waiting.SelectedIndex >= 0)
                pendingJobs.RemoveAt(waiting.SelectedIndex);
            RefreshQueueDisplay();
        }, "removeQueueJob");
        var open = ActionButton(T("Show Result", "Ergebnis anzeigen"), () =>
        {
            if (done.SelectedItem is not ListBoxItem { Tag: CompletedJob finished } || !CanOpen)
                return;
            lastRun = finished.Job;
            results = finished.Results;
            cancelled = finished.Cancelled;
            openRejection = null;
            SwitchWorkspace(false);
            RenderState();
            dialog.Close();
        }, "openQueueResult");
        var cancelActive = ActionButton(T("Cancel Current Job", "Laufenden Auftrag abbrechen"), CancelRun, "cancelQueueJob");
        foreach (var button in new[] { pause, up, down, remove, cancelActive })
        {
            button.Margin = new Thickness(0, 0, 6, 4);
            actions.Children.Add(button);
        }

        var close = ActionButton(T("Close", "Schließen"), dialog.Close, "closeConversionQueue");
        close.HorizontalAlignment = HorizontalAlignment.Right;
        DockPanel.SetDock(close, Dock.Bottom);
        body.Children.Add(close);
        var lists = new Grid();
        for (int row = 0; row < 4; row++)
            lists.RowDefinitions.Add(new RowDefinition { Height = row % 2 == 0 ? GridLength.Auto : new GridLength(1, GridUnitType.Star) });
        var waitingLabel = Text(T("Waiting", "Wartend"), weight: FontWeights.SemiBold);
        lists.Children.Add(waitingLabel);
        Grid.SetRow(waiting, 1);
        lists.Children.Add(waiting);
        var completed = new DockPanel { Margin = new Thickness(0, 8, 0, 4) };
        DockPanel.SetDock(open, Dock.Right);
        completed.Children.Add(open);
        completed.Children.Add(Text(T("Finished", "Abgeschlossen"), weight: FontWeights.SemiBold));
        Grid.SetRow(completed, 2);
        lists.Children.Add(completed);
        Grid.SetRow(done, 3);
        lists.Children.Add(done);
        body.Children.Add(lists);

        void RefreshActions()
        {
            up.IsEnabled = waiting.SelectedIndex > 0;
            down.IsEnabled = waiting.SelectedIndex >= 0 && waiting.SelectedIndex + 1 < pendingJobs.Count;
            remove.IsEnabled = waiting.SelectedIndex >= 0;
            open.IsEnabled = CanOpen && done.SelectedIndex >= 0;
            cancelActive.IsEnabled = processingQueue && activeRun is { IsCancellationRequested: false };
            pause.Content = QueuePauseCaption;
        }
        waiting.SelectionChanged += (_, _) => RefreshActions();
        done.SelectionChanged += (_, _) => RefreshActions();
        updateQueueWindow = () =>
        {
            object? previous = (waiting.SelectedItem as ListBoxItem)?.Tag;
            waiting.Items.Clear();
            foreach (var job in pendingJobs)
            {
                string destination = job.ExactOutput ?? job.Options.Destination ?? job.Profile?.OutputDirectory
                    ?? T("Next to source", "Neben der Quelle");
                var item = new ListBoxItem
                {
                    Content = Text($"{JobLabel(job)} · {destination}"),
                    Tag = job,
                };
                AutomationProperties.SetAutomationId(item, $"pendingConversionJob{waiting.Items.Count}");
                waiting.Items.Add(item);
                if (ReferenceEquals(previous, job))
                    waiting.SelectedItem = item;
            }
            previous = (done.SelectedItem as ListBoxItem)?.Tag;
            done.Items.Clear();
            foreach (var job in completedJobs)
            {
                int ok = job.Results.Count(result => result.Ok);
                string outcome = job.Cancelled ? T("Cancelled", "Abgebrochen") : $"{ok} / {job.Results.Length}";
                var item = new ListBoxItem { Content = $"{JobLabel(job.Job)} · {outcome}", Tag = job };
                done.Items.Add(item);
                if (ReferenceEquals(previous, job))
                    done.SelectedItem = item;
            }
            RefreshActions();
        };
        dialog.Closed += (_, _) => { queueWindow = null; updateQueueWindow = null; };
        updateQueueWindow();
        dialog.Show();
    }

    private async Task<PlannedJob?> ShowBatchPlanAsync(ConversionJob job)
    {
        var panel = new DockPanel { Margin = new Thickness(18) };
        var dialog = Dialog(T("Review batch", "Stapel vorprüfen"), 720, 460, panel);
        AutomationProperties.SetAutomationId(dialog, "batchPlanWindow");
        using var lifetime = new CancellationTokenSource();
        var status = Text(T("Checking sources and destinations…", "Quellen und Ziele werden geprüft…"), Appearance.SecondaryKey);
        AutomationProperties.SetLiveSetting(status, AutomationLiveSetting.Polite);
        AutomationProperties.SetAutomationId(status, "batchPlanStatus");
        status.Margin = new Thickness(0, 0, 0, 8);
        DockPanel.SetDock(status, Dock.Top);
        panel.Children.Add(status);

        PlannedJob? decision = null;
        PlanEntry[] plan = [];
        void Confirm(PlanEntry[] keep, bool renameConflicts)
        {
            // Die CLI begrenzt die Auswahldatei in Bytes. Pfad-IDs halten
            // auch lange mehrsprachige Dateinamen aus dem Transport heraus.
            var selection = JsonSerializer.SerializeToElement(new { inputIDs = keep.Select(row => row.InputID) });
            if (JsonSerializer.SerializeToUtf8Bytes(selection).Length > 16 * 1024 * 1024)
            {
                Announce(status, T("The selection is too large. Split this batch.", "Die Auswahl ist zu groß. Bitte den Stapel aufteilen."));
                return;
            }
            decision = new PlannedJob(keep.Select(row => row.Input).ToArray(), renameConflicts, selection);
            dialog.Close();
        }
        var skip = ActionButton(T("Convert Available", "Verfügbare umwandeln"), () =>
        {
            var keep = plan.Where(row => !row.Conflict && row.MissingTools.Length == 0).ToArray();
            Confirm(keep, false);
        }, "batchPlanSkip");
        var rename = ActionButton(T("Rename Conflicts and Convert", "Konflikte umbenennen und umwandeln"), () =>
        {
            var keep = plan.Where(row => row.MissingTools.Length == 0).ToArray();
            Confirm(keep, true);
        }, "batchPlanRename");
        skip.IsEnabled = rename.IsEnabled = false;
        var stop = ActionButton(T("Cancel", "Abbrechen"), dialog.Close, "batchPlanCancel");
        stop.IsCancel = true;
        var buttons = CenterRow(stop, skip, rename);
        buttons.Margin = new Thickness(0, 8, 0, 0);
        DockPanel.SetDock(buttons, Dock.Bottom);
        panel.Children.Add(buttons);
        var table = new ListBox();
        AutomationProperties.SetAutomationId(table, "batchPlanEntries");
        panel.Children.Add(table);

        async Task ReadPlanAsync()
        {
            try
            {
                var response = await InvokeConversionAsync(job, lifetime.Token, plan: true);
                lifetime.Token.ThrowIfCancellationRequested();
                if (!response.Ok)
                    throw new InvalidDataException(response.Data.String("displayError") ?? response.Data.String("error")
                        ?? (response.Error.Length > 0 ? response.Error : T("The plan is unavailable.", "Die Vorprüfung ist nicht verfügbar.")));
                plan = response.Data.Array("results").Select(entry =>
                {
                    string? suggestion = entry.String("suggestedOutputDirectory") is { } path ? CliPath.Native(path) : null;
                    if (suggestion != null && !Path.IsPathFullyQualified(suggestion))
                        suggestion = null;
                    return new PlanEntry(
                        CliPath.Native(entry.String("enumeratedInput") ?? entry.String("input") ?? ""),
                        entry.String("inputID") ?? "", CliPath.Native(entry.String("outputDirectory") ?? ""),
                        entry.String("format") ?? "", entry.Array("missingTools").Select(tool => tool.AsString()).OfType<string>().ToArray(),
                        entry.IsTrue("conflict"), suggestion);
                }).ToArray();
                if (plan.Any(row => row.InputID.Length != 64 || !row.InputID.All(Uri.IsHexDigit)
                    || !Path.IsPathFullyQualified(row.Input) || !Path.IsPathFullyQualified(row.Output)))
                    throw new InvalidDataException(T("The plan contains an invalid path.", "Die Vorprüfung enthält einen ungültigen Pfad."));
                foreach (var row in plan)
                {
                    var item = new StackPanel { Margin = new Thickness(4) };
                    item.Children.Add(Text($"{Path.GetFileName(row.Input)} · {row.Format}", weight: FontWeights.SemiBold));
                    item.Children.Add(Text(row.Output, Appearance.SecondaryKey));
                    if (row.Conflict)
                        item.Children.Add(Text(T("Destination conflict", "Zielkonflikt") + " · "
                            + (row.SuggestedOutput ?? T("No alternative destination available",
                                "Kein alternatives Ziel verfügbar")), Appearance.WarningKey));
                    if (row.MissingTools.Length > 0)
                        item.Children.Add(Text(T("Missing tools", "Fehlende Werkzeuge") + " · "
                            + string.Join(", ", row.MissingTools), Appearance.WarningKey));
                    table.Items.Add(new ListBoxItem { Content = item, ToolTip = row.Input });
                }
                int conflicts = plan.Count(row => row.Conflict);
                string conflictCount = conflicts == 1
                    ? T("1 destination conflict", "1 Zielkonflikt")
                    : T($"{conflicts} destination conflicts", $"{conflicts} Zielkonflikte");
                Announce(status, T($"{plan.Length} inputs", $"{plan.Length} Quellen") + " · " + conflictCount);
                skip.IsEnabled = plan.Any(row => !row.Conflict && row.MissingTools.Length == 0);
                if (plan.All(row => !row.Conflict && row.MissingTools.Length == 0))
                    skip.Content = T("Convert", "Umwandeln");
                var renameable = plan.Where(row => row.Conflict && row.MissingTools.Length == 0).ToArray();
                rename.IsEnabled = renameable.Length > 0 && renameable.All(row => row.SuggestedOutput != null);
            }
            catch (OperationCanceledException) when (lifetime.IsCancellationRequested) { }
            catch (Exception error) when (IsOperationError(error))
            {
                Announce(status, DescribeError(error));
            }
        }

        Task? reading = null;
        dialog.Loaded += (_, _) => reading = ReadPlanAsync();
        dialog.Closed += (_, _) => lifetime.Cancel();
        inspecting = true;
        RefreshEnablement();
        try
        {
            dialog.ShowDialog();
            if (reading != null)
                await reading;
        }
        finally
        {
            inspecting = false;
            RefreshEnablement();
        }
        return decision;
    }
}
