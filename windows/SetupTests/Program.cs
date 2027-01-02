using PoorMansText.Setup;
using System.Diagnostics;
using System.IO.MemoryMappedFiles;

var folder = Directory.CreateTempSubdirectory("pmt-manager-test-");
try
{
    var file = Path.Combine(folder.FullName, "Manager.exe");
    using var broken = new InterruptedCopy();
    try { SafePaths.CopyWorker(broken, file); throw new Exception("Kopierabbruch übergangen."); }
    catch (IOException) when (broken.Started) { }
    if (File.Exists(file)) throw new Exception("Teilkopie zurückgeblieben.");
    using var source = new MemoryStream("Manager"u8.ToArray());
    SafePaths.CopyWorker(source, file);
    string hash = SafePaths.Hash(file);
    bool called = false;
    var result = SafePaths.RemoveOwnedFile(file, hash, () =>
    {
        called = true;
        throw new IOException("Fehler beim Austragen");
    });
    if (!called || result != Removal.Unavailable || !SafePaths.HashMatches(file, hash))
        throw new Exception("Manager bei fehlgeschlagenem Austragen verloren.");

    // Die Sicht bleibt nach dem Schließen des Datei-Handles aktiv. Erst die
    // Löschvormerkung für das gemappte Objekt muss scheitern.
    using (var mapping = MemoryMappedFile.CreateFromFile(file, FileMode.Open, null, 0, MemoryMappedFileAccess.Read))
    using (var view = mapping.CreateViewAccessor(0, 0, MemoryMappedFileAccess.Read))
    {
        mapping.Dispose();
        called = false;
        result = SafePaths.RemoveOwnedFile(file, hash, () => called = true);
        if (called || result is not (Removal.InUse or Removal.Unavailable) || !File.Exists(file))
            throw new Exception("Vor bestätigter Löschvormerkung ausgetragen.");
    }
    if (SafePaths.RemoveOwnedFile(file, hash, () => called = true) != Removal.Removed || !called || File.Exists(file))
        throw new Exception("Erneute Deinstallation fehlgeschlagen.");
    SafePaths.CopyWorker(new MemoryStream("Retired"u8.ToArray()), file);
    hash = SafePaths.Hash(file);
    using (var locked = File.Open(file, FileMode.Open, FileAccess.Read, FileShare.Read))
    {
        try
        {
            using var unexpected = SafePaths.ReserveExecutable(file, out _);
            throw new Exception("Benutzte EXE wurde zur Bereinigung reserviert.");
        }
        catch (IOException) { }
    }
    using (var reservation = SafePaths.ReserveExecutable(file, out _) ?? throw new Exception("EXE fehlt."))
    {
        try
        {
            using var unexpected = File.OpenRead(file);
            throw new Exception("Ein neues Handle konnte die reservierte EXE öffnen.");
        }
        catch (IOException) { }
        if (SafePaths.RemoveOwnedFile(reservation, hash) != Removal.Removed)
            throw new Exception("Reservierte EXE nicht entfernt.");
    }
    if (File.Exists(file)) throw new Exception("EXE nach Bereinigung erhalten.");
    Directory.CreateDirectory(file);
    File.WriteAllText(Path.Combine(file, "foreign.txt"), "preserve");
    using (var replaced = SafePaths.ReserveExecutable(file, out bool changed))
    {
        if (!changed && (replaced == null || SafePaths.RemoveOwnedFile(replaced, hash) != Removal.Changed))
            throw new Exception("Ein ersetzender Ordner gilt als gesperrte EXE.");
    }
    if (File.ReadAllText(Path.Combine(file, "foreign.txt")) != "preserve")
        throw new Exception("Inhalt des ersetzenden Ordners verändert.");
    var readOnly = Path.Combine(folder.FullName, "ReadOnly.exe");
    SafePaths.CopyWorker(new MemoryStream("Retired"u8.ToArray()), readOnly);
    File.SetAttributes(readOnly, FileAttributes.ReadOnly);
    try
    {
        using var unexpected = SafePaths.ReserveExecutable(readOnly, out _);
        throw new Exception("Die schreibgeschützte EXE wurde wie eine frei entfernbare Datei behandelt.");
    }
    catch (SafePaths.ReadOnlyExecutableException error) when (error.Message.Contains(readOnly)) { }
    finally { File.SetAttributes(readOnly, FileAttributes.Normal); }
    if (!File.Exists(readOnly)) throw new Exception("Die schreibgeschützte EXE wurde verändert.");
    string guest = Path.Combine(folder.FullName, "Guest.exe");
    File.Copy(Path.Combine(Environment.SystemDirectory, "cmd.exe"), guest);
    using var running = Process.Start(new ProcessStartInfo(guest)
    {
        ArgumentList = { "/d", "/c", "pause" },
        UseShellExecute = false,
        CreateNoWindow = true,
        RedirectStandardInput = true,
        RedirectStandardOutput = true,
    }) ?? throw new Exception("Testprozess nicht gestartet.");
    try
    {
        if (running.WaitForExit(300)) throw new Exception("Testprozess wartet nicht auf Eingabe.");
        try
        {
            using var reserved = SafePaths.ReserveExecutable(guest, out _);
            throw new Exception("Eine direkt gestartete, gemappte EXE konnte reserviert werden.");
        }
        catch (IOException) { }
    }
    finally
    {
        running.StandardInput.Close();
        if (!running.WaitForExit(3000)) { running.Kill(); running.WaitForExit(); }
    }
    Console.WriteLine("Teilkopie, Löschvormerkung, Austragen, Wiederholung, EXE-Reservierung und gemappte EXE geprüft.");
}
finally { folder.Delete(true); }

sealed class InterruptedCopy : MemoryStream
{
    public bool Started { get; private set; }
    public override void CopyTo(Stream destination, int bufferSize)
    {
        destination.Write("partial"u8);
        Started = true;
        throw new IOException("Kopieren unterbrochen");
    }
}
