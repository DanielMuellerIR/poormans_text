using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using Microsoft.Win32.SafeHandles;
using static PoorMansText.Setup.Program;

namespace PoorMansText.Setup;

internal enum Removal { Removed, Changed, InUse, Unavailable }

internal static class SafePaths
{
    private sealed class UnsafePathException(string message) : IOException(message) { }

    internal sealed class ReadOnlyExecutableException(string path) : IOException(
        T("Clear the read-only attribute of the program file before retrying: ",
          "Entfernen Sie vor dem erneuten Versuch den Schreibschutz der Programmdatei: ") + path) { }

    internal static string Child(string root, string relative)
    {
        if (relative.Split('/').Any(part => !SafeName(part)))
            throw new InvalidDataException(T("Unsafe bundle path: ", "Unsicherer Paketpfad: ") + relative);
        return Path.Combine(root, relative.Replace('/', Path.DirectorySeparatorChar));
    }

    private static bool SafeName(string name)
    {
        if (name.Length is 0 or > 255 || name.EndsWith('.') || name.EndsWith(' ') ||
            name.Any(character => character < 32 || "<>:\"/\\|?*".Contains(character)))
            return false;
        string stem = name.Split('.')[0].TrimEnd().ToUpperInvariant();
        return stem is not ("CON" or "PRN" or "AUX" or "NUL" or "CONIN$" or "CONOUT$") &&
            !Regex.IsMatch(stem, @"\A(?:COM|LPT)[0-9¹²³]\z");
    }

    internal static void Check(string path)
    {
        string full = Path.GetFullPath(path);
        string root = Path.GetPathRoot(full)!;
        if (root.Length != 3 || root[1] != Path.VolumeSeparatorChar ||
            new DriveInfo(root).DriveType is not (DriveType.Fixed or DriveType.Removable or DriveType.Ram))
            throw new UnsafePathException(T("The user installation needs a local drive: ", "Die Benutzerinstallation benötigt ein lokales Laufwerk: ") + path);

        string cursor = root;
        foreach (string part in full[root.Length..].Split(Path.DirectorySeparatorChar, StringSplitOptions.RemoveEmptyEntries))
        {
            cursor = Path.Combine(cursor, part);
            FileAttributes attributes;
            try { attributes = File.GetAttributes(cursor); }
            catch (FileNotFoundException) { return; }
            catch (DirectoryNotFoundException) { return; }
            if ((attributes & FileAttributes.ReparsePoint) != 0)
                throw new UnsafePathException(T("Windows links and junctions are not used by setup: ", "Windows-Verweise und Junctions werden vom Setup nicht verwendet: ") + cursor);
        }
    }

    internal static void CreateDirectory(string path)
    {
        Check(path);
        Directory.CreateDirectory(path);
        Check(path);
    }

    internal static bool IsHash(string value) => value.Length == 64 && value.All(Uri.IsHexDigit);

    internal static string Hash(string path)
    {
        Check(path);
        using var stream = File.OpenRead(path);
        return Convert.ToHexString(SHA256.HashData(stream));
    }

    internal static bool HashMatches(string path, string expected) =>
        IsHash(expected) && string.Equals(Hash(path), expected, StringComparison.OrdinalIgnoreCase);

    internal static SafeFileHandle? ReserveExecutable(string path, out bool changed)
    {
        changed = false;
        try { Check(path); }
        catch (UnsafePathException)
        {
            changed = true;
            return null;
        }
        // BACKUP_SEMANTICS lässt auch einen inzwischen eingesetzten Ordner
        // öffnen. Die Typprüfung und jede Löschvormerkung folgen am Handle.
        var handle = CreateFileW(path, GenericRead | GenericWrite | Delete, 0, IntPtr.Zero,
            OpenExisting, FileOpenReparsePoint | FileBackupSemantics, IntPtr.Zero);
        if (!handle.IsInvalid)
        {
            if (GetFileInformationByHandleEx(handle, FileAttributeTagInfo, out TagInformation info, 8)
                && IsReadOnlyFile((FileAttributes)info.Attributes))
            {
                handle.Dispose();
                throw new ReadOnlyExecutableException(path);
            }
            return handle;
        }
        int error = Marshal.GetLastWin32Error();
        handle.Dispose();
        if (error is 2 or 3)
            return null;
        try
        {
            // Der Schreibzugriff auf einen Ordner kann bereits beim Öffnen
            // scheitern. Die Attributabfrage folgt dem letzten Verweis nicht.
            var attributes = File.GetAttributes(path);
            changed = (attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0;
            if (changed) return null;
            if (IsReadOnlyFile(attributes)) throw new ReadOnlyExecutableException(path);
        }
        catch (FileNotFoundException) { return null; }
        catch (DirectoryNotFoundException) { return null; }
        throw new IOException("Cannot reserve the program file: " + path,
            new System.ComponentModel.Win32Exception(error));
    }

    private static bool IsReadOnlyFile(FileAttributes attributes) =>
        (attributes & (FileAttributes.ReadOnly | FileAttributes.Directory | FileAttributes.ReparsePoint)) ==
        FileAttributes.ReadOnly;

    internal static Removal RemoveOwnedFile(string path, string expected, Action? afterMark = null)
    {
        try { Check(path); }
        catch (UnsafePathException) { return Removal.Changed; }
        catch (IOException) { return Removal.Unavailable; }
        catch (UnauthorizedAccessException) { return Removal.Unavailable; }
        if (!IsHash(expected))
            return Removal.Changed;

        // Das Prüfen und Markieren zum Löschen geschieht am selben Handle.
        // Fehlendes FileShare.Write/Delete verhindert Änderungen nach der Prüfung.
        // Den Manager bis zum Austragen exklusiv gegen Start und Austausch
        // sperren. Eine laufende EXE lehnt bereits den Schreibzugriff ab.
        uint access = GenericRead | Delete | (afterMark == null ? 0u : GenericWrite);
        using var handle = CreateFileW(path, access, afterMark == null ? ShareRead : 0u, IntPtr.Zero,
            OpenExisting, FileOpenReparsePoint | FileBackupSemantics, IntPtr.Zero);
        if (handle.IsInvalid)
        {
            int error = Marshal.GetLastWin32Error();
            return error switch
            {
                2 or 3 => Removal.Removed,
                32 or 33 or 1224 => Removal.InUse,
                _ => Removal.Unavailable
            };
        }

        return RemoveOwnedFile(handle, expected, afterMark);
    }

    internal static Removal RemoveOwnedFile(SafeFileHandle handle, string expected, Action? afterMark = null)
    {
        if (!IsHash(expected))
            return Removal.Changed;
        if (!GetFileInformationByHandleEx(handle, FileAttributeTagInfo, out TagInformation attributes, 8))
            return Removal.Unavailable;
        if ((attributes.Attributes & ((uint)FileAttributes.ReparsePoint | (uint)FileAttributes.Directory |
            (uint)FileAttributes.ReadOnly)) != 0)
            return Removal.Changed;

        if (!GetFileInformationByHandleEx(handle, FileStandardInfo, out StandardInformation standard, 24))
            return Removal.Unavailable;
        if (standard.NumberOfLinks != 1)
            return Removal.Changed;

        try
        {
            // Der Aufrufer hält das Handle bis zum Ende seiner Bereinigung.
            using var borrowed = new SafeFileHandle(handle.DangerousGetHandle(), ownsHandle: false);
            using var stream = new FileStream(borrowed, FileAccess.Read);
            if (!string.Equals(Convert.ToHexString(SHA256.HashData(stream)), expected, StringComparison.OrdinalIgnoreCase))
                return Removal.Changed;

            uint delete = 1;
            if (!SetFileInformationByHandle(handle, FileDispositionInfo, ref delete, 4))
                // Auch eine gemappte EXE kann nach erfolgreichem Öffnen
                // erst die Löschvormerkung mit ERROR_ACCESS_DENIED abweisen.
                return Marshal.GetLastWin32Error() is 5 or 32 or 33 or 1224 ? Removal.InUse : Removal.Unavailable;
            try
            {
                afterMark?.Invoke();
                return Removal.Removed;
            }
            catch
            {
                // Schlägt das Austragen fehl, den Manager am noch offenen,
                // exklusiven Handle für den nächsten Versuch erhalten.
                CancelRemoval(handle);
                throw;
            }
        }
        catch (IOException) { return Removal.Unavailable; }
        catch (UnauthorizedAccessException) { return Removal.Unavailable; }
    }

    internal static void CancelRemoval(SafeFileHandle handle)
    {
        uint delete = 0;
        if (!SetFileInformationByHandle(handle, FileDispositionInfo, ref delete, 4))
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
    }

    internal static void CopyWorker(Stream source, string destination)
    {
        Check(destination);
        using var handle = CreateFileW(destination, GenericWrite | Delete, 0, IntPtr.Zero,
            1 /* CREATE_NEW */, FileOpenReparsePoint, IntPtr.Zero);
        if (handle.IsInvalid)
            throw new IOException("Cannot create the temporary setup file.",
                new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error()));
        using var output = new FileStream(handle, FileAccess.Write, bufferSize: 1);
        try
        {
            source.CopyTo(output);
            output.Flush(flushToDisk: true);
        }
        catch
        {
            // Auch eine unvollständige Kopie gehört uns. Ihr Pfad darf nach
            // dem Schließen des Handles nicht zum Löschen verwendet werden.
            uint delete = 1;
            if (!SetFileInformationByHandle(handle, FileDispositionInfo, ref delete, 4))
                throw new IOException("Cannot remove the partial setup file.",
                    new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error()));
            throw;
        }
    }

    private const uint GenericRead = 0x80000000;
    private const uint GenericWrite = 0x40000000;
    private const uint Delete = 0x00010000;
    private const uint ShareRead = 1;
    private const uint OpenExisting = 3;
    private const uint FileOpenReparsePoint = 0x00200000;
    private const uint FileBackupSemantics = 0x02000000;
    private const int FileStandardInfo = 1;
    private const int FileAttributeTagInfo = 9;
    private const int FileDispositionInfo = 4;

    [StructLayout(LayoutKind.Sequential)]
    private struct TagInformation
    {
        public uint Attributes;
        public uint Tag;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct StandardInformation
    {
        public long AllocationSize;
        public long EndOfFile;
        public uint NumberOfLinks;
        public byte DeletePending;
        public byte Directory;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(
        string path, uint access, uint share, IntPtr security, uint creation, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int fileInformationClass,
        out TagInformation information, uint size);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int fileInformationClass,
        out StandardInformation information, uint size);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetFileInformationByHandle(SafeFileHandle file, int fileInformationClass,
        ref uint information, uint size);
}
