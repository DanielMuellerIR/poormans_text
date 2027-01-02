using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Microsoft.Win32.SafeHandles;
using static PoorMansText.Setup.Program;

namespace PoorMansText.Setup;

internal sealed record Options(bool StartMenu = false, bool OpenWith = false, bool SendTo = false, bool Cli = false);

internal sealed record InstalledVersion(string Directory, string Version, Dictionary<string, string> Files, List<string> Directories);

internal sealed record SavedRegistryValue(string Data, bool IsNumber);

internal sealed record PendingRegistryWrite(string Id, SavedRegistryValue Value);

internal sealed record PendingPublication(
    string Id, string? PreviousHash, string NextHash, InstalledVersion Application, Options Options);

internal sealed record UninstallResult(bool Complete, List<string> Warnings);

internal sealed class State
{
    [JsonRequired]
    public string Format { get; set; } = Engine.StateFormat;
    [JsonRequired]
    public string Owner { get; set; } = Guid.NewGuid().ToString("N");
    public string? ManagerHash { get; set; }
    public PendingPublication? Pending { get; set; }
    public Dictionary<string, string> RetiredManagers { get; set; } = new(StringComparer.Ordinal);
    public InstalledVersion? Active { get; set; }
    public List<InstalledVersion> Retired { get; set; } = [];
    public Options Options { get; set; } = new();
    public Dictionary<string, string> Links { get; set; } = new(StringComparer.Ordinal);
    public Dictionary<string, SavedRegistryValue> RegistryValues { get; set; } = new(StringComparer.Ordinal);
    public List<string> RegistryKeys { get; set; } = [];
    public PendingRegistryWrite? RegistryWrite { get; set; }
    public InstalledVersion? PreparedApplication { get; set; }
}

internal static class Engine
{
    internal const string StateFormat = "org.poormans-text.windows-setup.1";
    internal const string GuiName = "PoorMansText.exe";
    internal const string CliName = "poormans-text.exe";
    internal static readonly string ProductVersion =
        typeof(Engine).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()!.InformationalVersion;
    internal static readonly string Root = Path.Combine(UserFolder(Environment.SpecialFolder.LocalApplicationData), "PoorMansText");
    internal static readonly string Applications = Path.Combine(Root, "Application");
    internal static readonly string Control = Path.Combine(Root, "Installer");
    internal static readonly string Manager = Path.Combine(Control, GuiName);
    private static readonly string StatePath = Path.Combine(Control, "state.json");
    private static readonly JsonSerializerOptions Json = new() { WriteIndented = true };

    internal static string UserFolder(Environment.SpecialFolder folder)
    {
        string path = Environment.GetFolderPath(folder);
        if (string.IsNullOrEmpty(path) || !Path.IsPathFullyQualified(path))
            throw new IOException(T("The Windows user folder is unavailable: ", "Der Windows-Benutzerordner ist nicht verfügbar: ") + folder);
        return path;
    }

    internal static State? ReadState()
    {
        SafePaths.Check(StatePath);
        if (!File.Exists(StatePath))
            return null;
        using var file = new FileStream(StatePath, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
        if (file.Length > 16 * 1024 * 1024)
            throw InvalidState();
        var state = JsonSerializer.Deserialize<State>(file) ?? throw InvalidState();
        if (state.Format != StateFormat || !Guid.TryParseExact(state.Owner, "N", out _) ||
            state.ManagerHash != null && !SafePaths.IsHash(state.ManagerHash))
            throw InvalidState();
        return state;
    }

    internal static void Save(State state)
    {
        string temporary = Path.Combine(Control, Guid.NewGuid().ToString("N") + ".json");
        try
        {
            using (var file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                JsonSerializer.Serialize(file, state, Json);
                file.Flush(flushToDisk: true);
            }
            State? prior = ReadState();
            if (prior != null && prior.Owner != state.Owner)
                throw InvalidState();
            File.Move(temporary, StatePath, overwrite: prior != null);
        }
        finally
        {
            if (File.Exists(temporary))
                File.Delete(temporary);
        }
    }

    internal static List<string> Install(Func<Options, Options> chooseOptions)
    {
        SafePaths.CreateDirectory(Control);
        SafePaths.CreateDirectory(Applications);
        using var installationLock = Lock();
        State state = ReadState() ?? new();
        var warnings = new List<string>();
        Artifacts.CheckRegistration(state);
        ResumePublication(state);
        if (!CleanPreparedApplication(state, warnings))
            throw new IOException(warnings[0]);
        if (state.Active != null && CompareVersions(ProductVersion, state.Active.Version) < 0)
            throw new InvalidOperationException(T("A newer version is already installed.", "Eine neuere Version ist bereits installiert."));

        string? managerHash = ReadFileHash(Manager);
        if (managerHash != null && !SameHash(managerHash, state.ManagerHash))
            throw new IOException(T("The setup manager belongs to a different installation: ", "Der Setup-Manager gehört zu einer anderen Installation: ") + Manager);

        Options options = chooseOptions(state.Options);
        string executable = Environment.ProcessPath ?? throw new IOException("Setup executable unavailable.");
        string executableHash = SafePaths.Hash(executable);
        var application = Extract(state);
        state.PreparedApplication = null;
        string? staging = null;
        bool saved = false;
        try
        {
            if (SameHash(managerHash, executableHash))
            {
                CommitApplication(state, application, options);
                Save(state);
                saved = true;
            }
            else
            {
                string id = Guid.NewGuid().ToString("N");
                staging = ManagerTransactionPath("next", id);
                // Erst das Ersatzprogramm abschließen, dann seine Identität
                // und das entpackte Bundle vor jedem Namenswechsel sichern.
                using (var source = File.OpenRead(executable))
                using (var target = new FileStream(staging, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    source.CopyTo(target);
                    target.Flush(flushToDisk: true);
                }
                string stagedHash = SafePaths.Hash(staging);
                if (!SameHash(executableHash, stagedHash))
                    throw InvalidState();
                state.Pending = new PendingPublication(id, managerHash, stagedHash, application, options);
                Save(state);
                saved = true;
                ResumePublication(state);
            }
        }
        finally
        {
            if (!saved)
            {
                _ = RemoveInstalledFiles(application, []);
                if (staging != null)
                    _ = SafePaths.RemoveOwnedFile(staging, executableHash);
            }
        }

        Artifacts.Apply(state, warnings);
        return warnings;
    }

    private static void ResumePublication(State state, bool cancelUnpublished = false)
    {
        if (state.Pending is not { } pending)
            return;
        if (!SafePaths.IsHash(pending.NextHash) ||
            pending.PreviousHash is { } oldHash && (!SafePaths.IsHash(oldHash) || !SameHash(oldHash, state.ManagerHash)) ||
            SameHash(pending.NextHash, pending.PreviousHash))
            throw InvalidState();

        string staged = ManagerTransactionPath("next", pending.Id);
        string backup = ManagerTransactionPath("previous", pending.Id);
        string? currentHash = ReadFileHash(Manager);
        string? backupHash = ReadFileHash(backup);
        if (backupHash != null && !SameHash(backupHash, pending.PreviousHash))
            throw InvalidState();

        if (cancelUnpublished && !SameHash(currentHash, pending.NextHash))
        {
            // Der registrierte Deinstaller kann selbst der alte Manager sein.
            // Beim Deinstallieren muss die noch unveröffentlichte EXE diese
            // laufende Instanz nicht ersetzen.
            if (currentHash != null && !SameHash(currentHash, pending.PreviousHash))
                throw InvalidState();
            if (currentHash == null && pending.PreviousHash != null)
            {
                if (backupHash == null)
                    throw InvalidState();
                File.Move(backup, Manager);
            }
            RememberRetiredManagers(state, pending, staged, backup);
            state.Retired.Add(pending.Application);
            state.Pending = null;
            Save(state);
            return;
        }

        string directory = ApplicationDirectory(pending.Application);
        var applicationFiles = new Dictionary<string, string>(pending.Application.Files, StringComparer.OrdinalIgnoreCase);
        if (!applicationFiles.TryGetValue(GuiName, out string? guiHash) ||
            !applicationFiles.TryGetValue(CliName, out string? cliHash) ||
            !SameHash(ReadFileHash(SafePaths.Child(directory, GuiName)), guiHash) ||
            !SameHash(ReadFileHash(SafePaths.Child(directory, CliName)), cliHash))
            throw InvalidState();

        if (!SameHash(currentHash, pending.NextHash))
        {
            if (!SameHash(ReadFileHash(staged), pending.NextHash))
                throw InvalidState();
            if (currentHash != null)
            {
                if (!SameHash(currentHash, pending.PreviousHash) || backupHash != null)
                    throw InvalidState();
                File.Replace(staged, Manager, backup);
            }
            else
            {
                // Der alte Name kann nach einem unterbrochenen Austausch
                // bereits im Sicherungspfad liegen.
                if (pending.PreviousHash != null && backupHash == null)
                    throw InvalidState();
                File.Move(staged, Manager);
            }
            if (!SameHash(ReadFileHash(Manager), pending.NextHash))
                throw InvalidState();
        }

        RememberRetiredManagers(state, pending, staged, backup);
        state.ManagerHash = pending.NextHash;
        state.Pending = null;
        CommitApplication(state, pending.Application, pending.Options);
        Save(state);
    }

    private static void RememberRetiredManagers(State state, PendingPublication pending, string staged, string backup)
    {
        if (pending.PreviousHash != null)
            state.RetiredManagers[Path.GetFileName(backup)] = pending.PreviousHash;
        state.RetiredManagers[Path.GetFileName(staged)] = pending.NextHash;
    }

    private static string ManagerTransactionPath(string kind, string id)
    {
        if (!Guid.TryParseExact(id, "N", out _))
            throw InvalidState();
        return SafePaths.Child(Control, "." + kind + "-" + id + ".exe");
    }

    private static string? ReadFileHash(string path)
    {
        SafePaths.Check(path);
        if (Directory.Exists(path))
            throw InvalidState();
        return File.Exists(path) ? SafePaths.Hash(path) : null;
    }

    private static bool SameHash(string? left, string? right) =>
        left != null && string.Equals(left, right, StringComparison.OrdinalIgnoreCase);

    private static void CommitApplication(State state, InstalledVersion application, Options options)
    {
        if (state.Active != null)
            state.Retired.Add(state.Active);
        state.Active = application;
        state.Options = options;
    }

    internal static UninstallResult Uninstall(string? expectedStateHash = null)
    {
        if (ReadState() == null)
            return new(true, []);
        using var installationLock = Lock(wait: expectedStateHash != null);
        State? state = ReadState();
        if (state == null || expectedStateHash != null && !SafePaths.HashMatches(StatePath, expectedStateHash))
            return new(true, []);
        ResumePublication(state, cancelUnpublished: true);
        if (state.Active != null)
            state.Retired.Add(state.Active);
        state.Active = null;
        state.Options = new();
        Save(state);

        var warnings = new List<string>();
        bool preparedRemoved = CleanPreparedApplication(state, warnings);
        CleanRetired(state, warnings);
        bool hasRetiredFiles = !preparedRemoved || state.Retired.Count != 0 || state.RetiredManagers.Count != 0;
        bool integrationsRemoved = Artifacts.RemoveIntegrations(state, warnings);
        if (hasRetiredFiles || !integrationsRemoved)
            return new(false, warnings);

        bool unregistered = false;
        void Unregister()
        {
            if (unregistered) return;
            Artifacts.CompleteUninstall(state, warnings);
            unregistered = true;
        }

        if (state.ManagerHash != null)
        {
            if (string.Equals(Environment.ProcessPath, Manager, StringComparison.OrdinalIgnoreCase))
            {
                ScheduleManagerRemoval(state.ManagerHash, SafePaths.Hash(StatePath));
                warnings.Add(T("The setup manager will be removed after this process exits. If it is still in use, run the uninstaller again.",
                    "Der Setup-Manager wird nach Ende dieses Prozesses entfernt. Falls er weiter verwendet wird, starten Sie die Deinstallation erneut."));
                return new(false, warnings);
            }

            var removal = SafePaths.RemoveOwnedFile(Manager, state.ManagerHash, Unregister);
            if (expectedStateHash != null)
            {
                // Der Loader kann die EXE unter Emulation nach dem Prozessende
                // noch kurz sperren. Der Installationszustand bleibt gesperrt.
                for (int attempt = 0; attempt < 40 && removal == Removal.InUse; ++attempt)
                {
                    Thread.Sleep(250);
                    removal = SafePaths.RemoveOwnedFile(Manager, state.ManagerHash, Unregister);
                }
            }
            if (removal is Removal.InUse or Removal.Unavailable)
            {
                warnings.Add(T("The setup manager could not be removed. Close it and run the uninstaller again.",
                    "Der Setup-Manager konnte nicht entfernt werden. Schließen Sie ihn und starten Sie die Deinstallation erneut."));
                return new(false, warnings);
            }
            if (removal == Removal.Changed)
                warnings.Add(T("The setup manager was kept: ", "Der Setup-Manager wurde erhalten: ") + Manager);
        }

        Unregister();
        SafePaths.Check(StatePath);
        File.Delete(StatePath);
        RemoveEmpty(Applications);
        return new(true, warnings);
    }

    private static FileStream Lock(bool wait = false)
    {
        string path = Path.Combine(Control, "setup.lock");
        SafePaths.Check(path);
        long deadline = Environment.TickCount64 + 10_000;
        while (true)
        {
            try { return new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
            catch (IOException exception) when (wait && (exception.HResult & 0xffff) is 32 or 33 &&
                Environment.TickCount64 < deadline)
            {
                Thread.Sleep(50);
            }
            catch (IOException exception)
            {
                throw new IOException(T("Setup is already in use.", "Das Setup wird bereits verwendet."), exception);
            }
        }
    }

    private static InvalidDataException InvalidState() => new(T(
        "An unrecognized installer state already exists. It was kept.",
        "Ein unbekannter Installationszustand ist bereits vorhanden. Er wurde erhalten."));

    private static int CompareVersions(string left, string right)
    {
        ValidationOfVersion(left);
        ValidationOfVersion(right);
        var a = left.Split('-', '+');
        var b = right.Split('-', '+');
        int result = Version.Parse(a[0]).CompareTo(Version.Parse(b[0]));
        if (result != 0)
            return result;
        string? prereleaseA = left.Contains('-') ? a[1] : null;
        string? prereleaseB = right.Contains('-') ? b[1] : null;
        if (prereleaseA == prereleaseB)
            return 0;
        if (prereleaseA == null || prereleaseB == null)
            return prereleaseA == null ? 1 : -1;
        string[] labelsA = prereleaseA.Split('.');
        string[] labelsB = prereleaseB.Split('.');
        for (int i = 0; i < Math.Min(labelsA.Length, labelsB.Length); ++i)
        {
            bool numericA = long.TryParse(labelsA[i], out long valueA);
            bool numericB = long.TryParse(labelsB[i], out long valueB);
            int order = numericA && numericB ? valueA.CompareTo(valueB) :
                numericA != numericB ? numericA ? -1 : 1 : string.CompareOrdinal(labelsA[i], labelsB[i]);
            if (order != 0)
                return order;
        }
        return labelsA.Length.CompareTo(labelsB.Length);
    }

    private static void ValidationOfVersion(string version)
    {
        if (!Regex.IsMatch(version, @"\A[0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?(?:-[a-zA-Z0-9.-]+)?\z") ||
            version.Length > 64 || !Version.TryParse(version.Split('-')[0], out _))
            throw new InvalidDataException(T("Invalid setup version.", "Ungültige Setup-Version."));
    }

    private static InstalledVersion Extract(State state)
    {
        ValidationOfVersion(ProductVersion);
        const long maxFileSize = 1024L * 1024 * 1024;
        const long maxAllFiles = 6 * maxFileSize;
        using var resource = typeof(Engine).Assembly.GetManifestResourceStream("PoorMansText.Setup.Payload.zip")
            ?? throw new InvalidDataException(T("Setup contains no application bundle.", "Das Setup enthält kein Programmpaket."));
        using var archive = new ZipArchive(resource, ZipArchiveMode.Read);
        if (archive.Entries.Count > 20_000)
            throw new InvalidDataException(T("The application bundle has too many entries.", "Das Programmpaket enthält zu viele Einträge."));

        string id = Guid.NewGuid().ToString("N");
        string stage = Path.Combine(Applications, ".stage-" + id);
        string versionDirectory = "pmt-" + ProductVersion + "-" + id;
        var files = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var directories = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var entries = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        long total = 0;
        Directory.CreateDirectory(stage);
        var buffer = new byte[128 * 1024];
        bool journaled = false;
        try
        {
            foreach (var entry in archive.Entries)
            {
                string name = entry.FullName.Replace('\\', '/');
                bool isDirectory = name.EndsWith('/');
                string relative = isDirectory ? name[..^1] : name;
                string destination = SafePaths.Child(stage, relative);
                if (!entries.Add(relative) || ((entry.ExternalAttributes >> 16) & 0xF000) == 0xA000 ||
                    (entry.ExternalAttributes & (int)FileAttributes.ReparsePoint) != 0 ||
                    entry.Length > maxFileSize || entry.Length > maxAllFiles - total ||
                    isDirectory && entry.Length != 0)
                    throw new InvalidDataException(T("Invalid entry in the application bundle: ", "Ungültiger Eintrag im Programmpaket: ") + relative);

                string? directory = isDirectory ? relative : Parent(relative);
                for (string? part = directory; part != null; part = Parent(part))
                    directories.Add(part);
                if (isDirectory)
                {
                    Directory.CreateDirectory(destination);
                    continue;
                }

                Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
                using var input = entry.Open();
                using var output = new FileStream(destination, FileMode.CreateNew, FileAccess.Write, FileShare.None);
                using var digest = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
                long actual = 0;
                for (int length; (length = input.Read(buffer)) != 0;)
                {
                    actual += length;
                    if (actual > entry.Length)
                        throw new InvalidDataException(T("A bundle entry exceeded its declared length.", "Ein Paketeintrag überschreitet seine angegebene Länge."));
                    output.Write(buffer, 0, length);
                    digest.AppendData(buffer, 0, length);
                }

                if (actual != entry.Length)
                    throw new InvalidDataException(T("An application bundle entry is incomplete.", "Ein Eintrag des Programmpakets ist unvollständig."));
                total += actual;
                files.Add(relative, Convert.ToHexString(digest.GetHashAndReset()));
            }

            if (!files.ContainsKey(GuiName) || !files.ContainsKey(CliName))
                throw new InvalidDataException(T("The application bundle is incomplete.", "Das Programmpaket ist unvollständig."));

            var application = new InstalledVersion(versionDirectory, ProductVersion, files, directories.ToList());
            // Vor dem Umbenennen beide möglichen Ablageorte durch ihre
            // gemeinsame ID und das Dateiverzeichnis im Journal festhalten.
            state.PreparedApplication = application;
            Save(state);
            journaled = true;
            Directory.Move(stage, ApplicationDirectory(application));
            return application;
        }
        finally
        {
            if (!journaled && Directory.Exists(stage))
                Directory.Delete(stage, recursive: true);
        }

        static string? Parent(string path)
        {
            int index = path.LastIndexOf('/');
            return index < 0 ? null : path[..index];
        }
    }

    private static string ApplicationDirectory(InstalledVersion version)
    {
        if (!Regex.IsMatch(version.Directory, @"\Apmt-[a-zA-Z0-9.-]+-[a-f0-9]{32}\z"))
            throw InvalidState();
        return SafePaths.Child(Applications, version.Directory);
    }

    private static bool CleanPreparedApplication(State state, List<string> warnings)
    {
        if (state.PreparedApplication is not { } application)
            return true;
        string published = ApplicationDirectory(application);
        string stage = SafePaths.Child(Applications, ".stage-" + application.Directory[^32..]);
        SafePaths.Check(stage);
        // Solange der Quellordner existiert, ist das Umbenennen unterblieben.
        // Ein zufällig bereits belegter Zielordner gehört in diesem Fall nicht uns.
        if (RemoveInstalledFiles(application, Directory.Exists(stage) ? stage : published, warnings))
        {
            warnings.Add(T("The interrupted installation could not be removed. Close the app and run setup again.",
                "Die unterbrochene Installation konnte nicht entfernt werden. Schließen Sie die App und starten Sie das Setup erneut."));
            return false;
        }
        state.PreparedApplication = null;
        Save(state);
        return true;
    }

    private static bool RemoveInstalledFiles(InstalledVersion version, List<string> warnings) =>
        RemoveInstalledFiles(version, ApplicationDirectory(version), warnings);

    private static bool RemoveInstalledFiles(InstalledVersion version, string directory, List<string> warnings)
    {
        var executables = new Dictionary<string, SafeFileHandle?>(StringComparer.OrdinalIgnoreCase);
        bool pending = false;
        try
        {
            try
            {
                // Keine Laufzeitdatei entfernen, solange ein bekanntes Programm
                // des Bundles läuft oder noch gestartet werden kann.
                foreach (string name in version.Files.Keys.Where(name =>
                    name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)))
                {
                    var handle = SafePaths.ReserveExecutable(SafePaths.Child(directory, name), out bool changed);
                    executables.Add(name, handle);
                    if (changed) Remove(name, Removal.Changed);
                }
            }
            catch (SafePaths.ReadOnlyExecutableException error)
            {
                warnings.Add(error.Message);
                return true;
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                return true;
            }

            // Eine gemappte EXE kann erst die Löschvormerkung ablehnen.
            // Bis alle EXEs geprüft sind, behalten wir die Handles und können
            // bereits gesetzte Vormerkungen am selben Objekt zurücknehmen.
            var marked = new List<SafeFileHandle>();
            bool allExecutablesChecked = false;
            try
            {
                foreach (var executable in executables)
                {
                    if (executable.Value is not { } handle)
                        continue;
                    var outcome = SafePaths.RemoveOwnedFile(handle, version.Files[executable.Key]);
                    if (outcome == Removal.Removed)
                        marked.Add(handle);
                    Remove(executable.Key, outcome);
                    if (pending)
                        return true;
                }
                allExecutablesChecked = true;
            }
            finally
            {
                if (!allExecutablesChecked)
                    foreach (var handle in marked)
                        SafePaths.CancelRemoval(handle);
            }

            foreach (var item in version.Files.Where(item => !executables.ContainsKey(item.Key)))
                Remove(item.Key, SafePaths.RemoveOwnedFile(SafePaths.Child(directory, item.Key), item.Value));
        }
        finally
        {
            foreach (var handle in executables.Values)
                handle?.Dispose();
        }

        void Remove(string name, Removal outcome)
        {
            pending |= outcome is Removal.InUse or Removal.Unavailable;
            if (outcome == Removal.Changed)
                warnings.Add(T("A changed file was kept: ", "Eine geänderte Datei wurde erhalten: ") + SafePaths.Child(directory, name));
        }

        foreach (string item in version.Directories.OrderByDescending(name => name.Length))
            RemoveEmpty(SafePaths.Child(directory, item));
        if (!RemoveEmpty(directory) && !pending)
            warnings.Add(T("Files left in ", "Dateien verblieben unter ") + directory);
        return pending;
    }

    private static void CleanRetired(State state, List<string> warnings)
    {
        state.Retired = state.Retired.Where(version =>
            string.Equals(version.Directory, state.Active?.Directory, StringComparison.OrdinalIgnoreCase) ||
            string.Equals(version.Directory, state.Pending?.Application.Directory, StringComparison.OrdinalIgnoreCase) ||
            string.Equals(version.Directory, state.PreparedApplication?.Directory, StringComparison.OrdinalIgnoreCase) ||
            RemoveInstalledFiles(version, warnings)).ToList();
        foreach (var item in state.RetiredManagers.ToArray())
        {
            if (!Regex.IsMatch(item.Key, @"\A\.(?:next|previous)-[a-fA-F0-9]{32}\.exe\z"))
                throw InvalidState();
            string path = SafePaths.Child(Control, item.Key);
            var outcome = SafePaths.RemoveOwnedFile(path, item.Value);
            if (outcome is not (Removal.InUse or Removal.Unavailable))
                state.RetiredManagers.Remove(item.Key);
            if (outcome == Removal.Changed)
                warnings.Add(T("The old setup manager was kept: ", "Der bisherige Setup-Manager wurde erhalten: ") + path);
        }

        if (state.Retired.Count != 0 || state.RetiredManagers.Count != 0)
            warnings.Add(T("Some program files remain. Close the app, resolve any issues listed above and run setup again.",
                "Einige Programmdateien sind noch vorhanden. Schließen Sie die App, beheben Sie die oben genannten Probleme und starten Sie das Setup erneut."));
        Save(state);
    }

    private static bool RemoveEmpty(string path)
    {
        try
        {
            SafePaths.Check(path);
            if (Directory.Exists(path))
                Directory.Delete(path, recursive: false);
            return true;
        }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
    }

    internal static void LaunchGui(ReadOnlySpan<string> arguments)
    {
        if (!Directory.Exists(Control))
            throw NotInstalled();
        // Setup und Launcher müssen denselben publizierten Zustand verwenden.
        // Während die GUI startet, bleibt die Sperre für andere Starts frei.
        InstalledVersion active;
        string activation = Guid.NewGuid().ToString("N");
        string eventName = @"Local\PoorMansText-Ready-" + activation;
        using var startup = new EventWaitHandle(false, EventResetMode.AutoReset, eventName);
        bool cleanup;
        using (Lock(wait: true))
        {
            var state = ReadState() ?? throw NotInstalled();
            active = state.Active ?? throw NotInstalled();
            string directory = ApplicationDirectory(active);
            string exe = SafePaths.Child(directory, GuiName);
            SafePaths.Check(exe);
            var start = new ProcessStartInfo(exe) { WorkingDirectory = directory, UseShellExecute = false };
            if (arguments is ["--", ..])
                arguments = arguments[1..];
            foreach (string argument in arguments)
                start.ArgumentList.Add(argument);
            bool hasRetiredFiles = state.Retired.Count != 0 || state.RetiredManagers.Count != 0;
            using var image = hasRetiredFiles ? File.OpenRead(exe) : null;
            cleanup = image != null && active.Files.TryGetValue(GuiName, out string? digest) &&
                SameHash(Convert.ToHexString(SHA256.HashData(image)), digest);
            if (cleanup)
                start.Environment["PMT_SETUP_READY"] = activation;
            else
                start.Environment.Remove("PMT_SETUP_READY");
            Process.Start(start)?.Dispose();
        }
        if (!cleanup || !startup.WaitOne(TimeSpan.FromSeconds(15)))
            return;
        try
        {
            using var installationLock = Lock(wait: true);
            State? state = ReadState();
            if (state?.Active?.Directory == active.Directory)
                CleanRetired(state, []);
        }
        catch (IOException) { /* Beim nächsten Start erneut versuchen. */ }
        catch (UnauthorizedAccessException) { /* Zum Start ist keine Bereinigung nötig. */ }
    }

    internal static void LaunchCli()
    {
        var active = ReadState()?.Active ?? throw NotInstalled();
        string directory = ApplicationDirectory(active);
        SafePaths.Check(directory);
        PowerShell("$env:Path = " + QuotePowerShell(directory + ";") + " + $env:Path; & " +
            QuotePowerShell(SafePaths.Child(directory, CliName)) + " --help", keepOpen: true);
    }

    private static IOException NotInstalled() =>
        new(T("Poor Man’s Text is not installed.", "Poor Man’s Text ist nicht installiert."));

    private static void ScheduleManagerRemoval(string digest, string stateHash)
    {
        // Nach Prozessende führt eine geprüfte Kopie denselben Deinstaller aus.
        // Der Zustands-Hash verhindert, dass sie eine neue Installation entfernt.
        SafePaths.Check(Path.GetTempPath());
        var folder = Directory.CreateTempSubdirectory("pmt-");
        string worker = Path.Combine(folder.FullName, GuiName);
        bool copied = false;
        try
        {
            SafePaths.Check(Manager);
            using (var source = File.OpenRead(Manager))
            {
                if (!SameHash(Convert.ToHexString(SHA256.HashData(source)), digest)) throw InvalidState();
                source.Position = 0;
                SafePaths.CopyWorker(source, worker);
                copied = true;
            }
            string script = $$"""
            Wait-Process -Id {{Environment.ProcessId}} -ErrorAction SilentlyContinue
            $ErrorActionPreference = 'Stop'
            $digest = {{QuotePowerShell(digest)}}
            $folder = {{QuotePowerShell(folder.FullName)}}
            $temp = {{QuotePowerShell(worker)}}
            try {
                for ($path = $temp; $path; $path = [IO.Path]::GetDirectoryName($path)) {
                    if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) { exit 1 }
                }
                $guard = [IO.File]::Open($temp, 'Open', 'Read', 'Read')
                try {
                    if ((Get-FileHash -InputStream $guard -Algorithm SHA256).Hash -ne $digest) { exit 1 }
                    $worker = Start-Process -FilePath $temp -ArgumentList 'finish-uninstall', {{QuotePowerShell(stateHash)}} -Wait -PassThru
                    exit $worker.ExitCode
                } finally { $guard.Dispose() }
            } finally {
                if ([IO.Directory]::Exists($folder) -and
                    -not ([IO.File]::GetAttributes($folder) -band [IO.FileAttributes]::ReparsePoint)) {
                    for ($attempt = 0; [IO.File]::Exists($temp) -and $attempt -lt 40; $attempt++) {
                        try {
                            if ([IO.File]::GetAttributes($temp) -band [IO.FileAttributes]::ReparsePoint) { break }
                            if ((Get-FileHash -LiteralPath $temp -Algorithm SHA256).Hash -ne $digest) { break }
                            [IO.File]::Delete($temp)
                        } catch { Start-Sleep -Milliseconds 250 }
                    }
                    if (-not [IO.Directory]::EnumerateFileSystemEntries($folder).GetEnumerator().MoveNext()) {
                        [IO.Directory]::Delete($folder)
                    }
                }
            }
            """;
            PowerShell(script, keepOpen: false);
        }
        catch
        {
            if (copied) _ = SafePaths.RemoveOwnedFile(worker, digest);
            RemoveEmpty(folder.FullName);
            throw;
        }
    }

    private static string QuotePowerShell(string value) => "'" + value.Replace("'", "''") + "'";

    private static void PowerShell(string script, bool keepOpen)
    {
        string system = UserFolder(Environment.SpecialFolder.System);
        string exe = Path.Combine(system, "WindowsPowerShell", "v1.0", "powershell.exe");
        var launch = new ProcessStartInfo(exe) { UseShellExecute = false, CreateNoWindow = !keepOpen };
        launch.ArgumentList.Add("-NoProfile");
        launch.ArgumentList.Add("-NoLogo");
        launch.ArgumentList.Add(keepOpen ? "-NoExit" : "-NonInteractive");
        launch.ArgumentList.Add("-EncodedCommand");
        launch.ArgumentList.Add(Convert.ToBase64String(Encoding.Unicode.GetBytes(script)));
        Process.Start(launch)?.Dispose();
    }
}
