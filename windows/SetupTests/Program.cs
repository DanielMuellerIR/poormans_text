using PoorMansText.Setup;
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
    Console.WriteLine("Teilkopie, Löschvormerkung, Austragen und erneuter Versuch geprüft.");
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
