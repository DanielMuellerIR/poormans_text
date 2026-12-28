using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace PoorMansText;

// Die Sperre gilt vom ersten Downloadbyte bis zum Ende des Setups. Nach einem
// Prozessabbruch darf nur genau die vermerkte NTFS-Datei entfernt werden.
internal sealed class UpdateDownload : IDisposable
{
    private readonly FileStream lease;
    private readonly string marker;
    private byte[]? identity;
    internal string FileName { get; }

    internal UpdateDownload(string folder)
    {
        string stem = Path.Combine(folder, $"setup-{Guid.NewGuid():N}");
        FileName = stem + ".exe";
        marker = stem + ".pending";
        lease = CreateExclusive(marker, asynchronous: false);
    }

    internal FileStream CreateFile(Action? beforeReceipt = null)
    {
        var file = CreateExclusive(FileName, asynchronous: true, deleteOnClose: true);
        try
        {
            beforeReceipt?.Invoke();
            var receipt = Receipt(file.SafeFileHandle);
            lease.Write(receipt);
            lease.Flush(true);
            // Erst die dauerhaft geschriebene Dateikennung übernimmt die
            // Bereinigung für den Fall eines Prozessabbruchs.
            uint flags = 0x8; // FILE_DISPOSITION_ON_CLOSE ohne FILE_DISPOSITION_DELETE
            if (!SetFileInformationByHandle(file.SafeFileHandle, 21 /* FileDispositionInfoEx */, ref flags, 4))
                throw new IOException("Cannot retain the update file.");
            identity = receipt;
            return file;
        }
        catch
        {
            MarkDeleted(file.SafeFileHandle);
            file.Dispose();
            throw;
        }
    }

    private static FileStream CreateExclusive(string path, bool asynchronous, bool deleteOnClose = false)
    {
        var handle = CreateFileW(path, 0x40010000 /* GENERIC_WRITE | DELETE */, 0, IntPtr.Zero,
            1 /* CREATE_NEW */, 0x00200000 | (asynchronous ? 0x40000000u : 0) |
            (deleteOnClose ? 0x04000000u : 0), IntPtr.Zero);
        if (handle.IsInvalid) throw new IOException("Cannot create the update file.");
        try { return new FileStream(handle, FileAccess.Write, asynchronous ? 81920 : 1, asynchronous); }
        catch { MarkDeleted(handle); handle.Dispose(); throw; }
    }

    internal FileStream OpenVerifiedIdentity()
    {
        var handle = CreateFileW(FileName, 0x80000000, 1 /* FILE_SHARE_READ */, IntPtr.Zero,
            3, 0x40200000 /* OVERLAPPED | OPEN_REPARSE_POINT */, IntPtr.Zero);
        try
        {
            if (handle.IsInvalid || identity == null || !identity.AsSpan().SequenceEqual(Receipt(handle)))
                throw new IOException("The update file changed.");
            return new FileStream(handle, FileAccess.Read, 81920, true);
        }
        catch { handle.Dispose(); throw; }
    }

    public void Dispose()
    {
        if (identity == null) MarkDeleted(lease.SafeFileHandle);
        lease.Dispose();
        if (identity != null) TryClean(marker);
    }

    internal static void CleanAbandoned(string folder)
    {
        foreach (var marker in Directory.EnumerateFiles(folder, "setup-*.pending"))
        {
            string stem = Path.GetFileNameWithoutExtension(marker);
            if (stem.StartsWith("setup-", StringComparison.Ordinal) && Guid.TryParseExact(stem[6..], "N", out _))
                TryClean(marker);
        }
    }

    private static void TryClean(string marker)
    {
        try
        {
            using var receipt = OpenExclusive(marker);
            if (receipt.IsInvalid) return;
            long length = RandomAccess.GetLength(receipt);
            if (length > ReceiptSize) return;
            Span<byte> expected = stackalloc byte[(int)length];
            int magicLength = Math.Min(Magic.Length, expected.Length);
            if (RandomAccess.Read(receipt, expected, 0) != length ||
                !expected[..magicLength].SequenceEqual(Magic[..magicLength]))
                return;
            using var file = OpenExclusive(Path.ChangeExtension(marker, ".exe"));
            if (file.IsInvalid)
            {
                if (Marshal.GetLastWin32Error() != 2) return;
            }
            else
            {
                if (length != ReceiptSize) return;
                if (expected.SequenceEqual(Receipt(file)) && !MarkDeleted(file)) return;
            }
            MarkDeleted(receipt);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            // Z. B. noch laufendes Setup. Der nächste Start versucht es erneut.
        }
    }

    private static ReadOnlySpan<byte> Magic => "PMT-UPD1"u8;
    private const int ReceiptSize = 8 + 24; // Kennung, Volume und 128-Bit-Dateinummer
    private static byte[] Receipt(SafeFileHandle file)
    {
        if (!GetFileInformationByHandleEx(file, 18 /* FileIdInfo */, out var id, 24))
            throw new IOException("Cannot identify the update file.");
        byte[] result = new byte[ReceiptSize];
        Magic.CopyTo(result);
        MemoryMarshal.Write(result.AsSpan(Magic.Length), in id);
        return result;
    }

    private static SafeFileHandle OpenExclusive(string path)
    {
        var handle = CreateFileW(path, 0x80010000 /* GENERIC_READ | DELETE */, 0, IntPtr.Zero,
            3 /* OPEN_EXISTING */, 0x00200000 /* OPEN_REPARSE_POINT */, IntPtr.Zero);
        if (!handle.IsInvalid && (File.GetAttributes(handle) & FileAttributes.ReparsePoint) != 0)
        {
            handle.Dispose();
            throw new IOException("Unexpected link in the update directory.");
        }
        return handle;
    }

    private static bool MarkDeleted(SafeFileHandle handle)
    {
        uint delete = 1;
        return SetFileInformationByHandle(handle, 4 /* FileDispositionInfo */, ref delete, 4);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct FileId { public ulong Volume, Low, High; }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string path, uint access, uint share, IntPtr security,
        uint creation, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int kind, out FileId id, uint size);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetFileInformationByHandle(SafeFileHandle file, int kind, ref uint info, uint size);
}
