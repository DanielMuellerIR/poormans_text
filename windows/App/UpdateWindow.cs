using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Interop;
using Microsoft.Win32;

namespace PoorMansText;

public sealed partial class MainWindow
{
    private CancellationTokenSource? checking;
    private bool manualCheck;

    // WPF- und Systemdialoge sperren das native Besitzerfenster, ohne
    // zwingend die WPF-Eigenschaft IsEnabled zu ändern.
    [DllImport("user32.dll")]
    private static extern bool IsWindowEnabled(IntPtr handle);

    private bool CanPromptForUpdate() =>
        IsVisible && CanOpen && OwnedWindows.Count == 0 && IsWindowEnabled(new WindowInteropHelper(this).Handle);

    private static readonly string InstallRoot = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PoorMansText");

    private static string? InstalledVersion()
    {
        try
        {
            using var registration = Registry.CurrentUser.OpenSubKey(
                @"Software\Microsoft\Windows\CurrentVersion\Uninstall\PoorMansText");
            return WindowsUpdate.InstalledVersion(name => registration?.GetValue(name) as string, Environment.ProcessPath);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Security.SecurityException) { }
        return null;
    }

    private static void CleanUpdateDownloads()
    {
        if (InstalledVersion() == null) return;
        try
        {
            var folder = Path.Combine(InstallRoot, "Updates");
            if (!Directory.Exists(folder)) return;
            CheckLocalPath(folder);
            UpdateDownload.CleanAbandoned(folder);
        }
        catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException)
        {
            Trace.TraceWarning(error.Message);
        }
    }

    private void AddUpdateMenu(MenuItem file)
    {
        if (InstalledVersion() == null)
            return;
        var check = MenuAction(T("Check for _Updates…", "Nach _Updates suchen…"), "", () => CheckUpdatesAsync(false));
        AutomationProperties.SetAutomationId(check, "checkUpdates");
        file.Items.Add(check);
        var automatic = automaticUpdateItem = new MenuItem
        {
            Header = T("Check for updates automatically", "Automatisch nach Updates suchen"),
            IsCheckable = true, IsChecked = preferences.AutomaticUpdates,
            ToolTip = T("Check GitHub at startup once a day. Installation requires your approval.",
                "Beim Start einmal täglich auf GitHub suchen. Erst nach deiner Bestätigung installieren.")
        };
        AutomationProperties.SetAutomationId(automatic, "automaticUpdates");
        automatic.Click += (_, _) =>
        {
            preferences.AutomaticUpdates = automatic.IsChecked;
            SaveSettings();
            if (!automatic.IsChecked && !manualCheck)
                checking?.Cancel();
        };
        file.Items.Add(automatic);
        file.Items.Add(new Separator());
    }

    private MenuItem? automaticUpdateItem;

    internal async Task CheckUpdatesAsync(bool automatic)
    {
        var now = DateTimeOffset.UtcNow;
        if (checking != null)
        {
            // Eine manuelle Suche während des Startchecks verwendet dessen Ergebnis.
            if (!automatic) manualCheck = true;
            return;
        }
        if (!automatic && OwnedWindows.Count != 0)
        {
            MessageBox.Show(this, T("Close the other Poor Man’s Text windows before checking for updates.",
                "Schließe vor der Updatesuche die weiteren Fenster von Poor Man’s Text."), Title);
            return;
        }
        if (!CanPromptForUpdate() || InstalledVersion() is not { } current)
            return;
        using var request = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        checking = request;
        manualCheck = !automatic;
        try
        {
            bool reserved = preferences.ReserveUpdateCheck(automatic, now);
            if (automaticUpdateItem != null)
                automaticUpdateItem.IsChecked = preferences.AutomaticUpdates;
            if (!reserved)
                return;
            var architecture = RuntimeInformation.ProcessArchitecture.ToString().ToLowerInvariant();
            var update = await WindowsUpdate.CheckAsync(current, architecture, request.Token);
            if (!CanPromptForUpdate() || request.IsCancellationRequested || InstalledVersion() != current)
                return;
            if (update == null)
            {
                if (manualCheck)
                    MessageBox.Show(this, T($"Version {current} is up to date.", $"Version {current} ist aktuell."),
                        Title, MessageBoxButton.OK, MessageBoxImage.Information);
                return;
            }
            var question = T($"Download version {update.Version} from GitHub ({update.Package.Size / 1048576} MiB), verify it and install it? Poor Man’s Text will restart.",
                $"Version {update.Version} von GitHub laden ({update.Package.Size / 1048576} MiB), prüfen und installieren? Poor Man’s Text startet danach neu.");
            if (MessageBox.Show(this, question, T("Update available", "Update verfügbar"),
                MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) == MessageBoxResult.Yes && CanPromptForUpdate())
                InstallUpdate(update, current);
        }
        catch (Exception error) when (error is not OutOfMemoryException)
        {
            if (manualCheck && CanPromptForUpdate())
                ShowError(T("Unable to retrieve or verify the signed update information.",
                    "Die signierten Updateinformationen konnten nicht abgerufen oder geprüft werden."));
        }
        finally { checking = null; }
    }

    private static void CheckLocalPath(string directory)
    {
        var path = new DirectoryInfo(directory);
        if (new DriveInfo(path.Root.FullName).DriveType != DriveType.Fixed)
            throw new InvalidDataException();
        for (var item = path; item != null; item = item.Parent)
            if ((item.Attributes & FileAttributes.ReparsePoint) != 0)
                throw new InvalidDataException();
    }

    private void InstallUpdate(WindowsUpdate update, string current)
    {
        using var cancel = new CancellationTokenSource(TimeSpan.FromMinutes(15));
        var panel = new StackPanel { Margin = new Thickness(20) };
        var dialog = Dialog(T("Software update", "Softwareupdate"), 440, 200, panel);
        AutomationProperties.SetAutomationId(dialog, "updateWindow");
        var label = CenterText(T("Downloading update…", "Update wird geladen…"), Appearance.SecondaryKey);
        var bar = new ProgressBar { Height = 8, Maximum = 100 };
        bool userCancelled = false;
        void Cancel()
        {
            userCancelled = true;
            cancel.Cancel();
        }
        var stop = ActionButton(T("Cancel", "Abbrechen"), Cancel, "cancelUpdate");
        AddSpaced(panel, label);
        AddSpaced(panel, bar);
        AddSpaced(panel, CenterRow(stop));
        bool installing = false, done = false;
        dialog.Closing += (_, e) =>
        {
            if (done) return;
            e.Cancel = true;
            if (!installing) Cancel();
        };
        dialog.Loaded += async (_, _) =>
        {
            bool success = false;
            try
            {
                CheckLocalPath(InstallRoot);
                var folder = Directory.CreateDirectory(Path.Combine(InstallRoot, "Updates")).FullName;
                CheckLocalPath(folder);
                using var owner = new UpdateDownload(folder);
                var download = owner.FileName;
                await using (var output = owner.CreateFile())
                    await update.DownloadAsync(output, new Progress<int>(p => bar.Value = p), cancel.Token);
                label.Text = T("Verifying download…", "Download wird geprüft…");
                CheckLocalPath(folder);
                if (File.GetAttributes(download).HasFlag(FileAttributes.ReparsePoint))
                    throw new InvalidDataException();
                using var file = owner.OpenVerifiedIdentity();
                await update.VerifyFileAsync(file, cancel.Token);
                cancel.Token.ThrowIfCancellationRequested();
                if (InstalledVersion() != current || !CanOpen)
                    throw new InvalidOperationException();
                installing = true;
                stop.IsEnabled = false;
                bar.IsIndeterminate = true;
                label.Text = T("Installing update…", "Update wird installiert…");
                // Das geprüfte Handle schützt die Datei vor Austausch bis zum Prozessende.
                using var setup = Process.Start(new ProcessStartInfo(download)
                {
                    WorkingDirectory = folder, UseShellExecute = false, CreateNoWindow = true,
                    ArgumentList = { "install", "--silent", "--lang", T("en", "de") }
                }) ?? throw new IOException();
                await setup.WaitForExitAsync();
                if (setup.ExitCode != 0)
                    throw new IOException();
                success = true;
            }
            catch (Exception error) when (error is not OutOfMemoryException)
            {
                if (!userCancelled || installing)
                    MessageBox.Show(dialog, T("Update failed. Check the connection and available disk space, then try again.",
                        "Update fehlgeschlagen. Prüfe Verbindung und freien Speicher und versuche es erneut."),
                        Title, MessageBoxButton.OK, MessageBoxImage.Error);
            }
            finally
            {
                done = true;
                dialog.DialogResult = success;
            }
        };
        if (dialog.ShowDialog() != true)
            return;
        SaveSettings();
        try
        {
            Process.Start(new ProcessStartInfo(Path.Combine(InstallRoot, "Installer", "PoorMansText.exe"))
                { UseShellExecute = false, ArgumentList = { "launch-gui" } })?.Dispose();
        }
        catch (Exception error) when (error is IOException or System.ComponentModel.Win32Exception)
        {
            ShowError(T("Update installed. Please reopen Poor Man’s Text.", "Update installiert. Bitte öffne Poor Man’s Text erneut."));
        }
        Close();
    }
}
