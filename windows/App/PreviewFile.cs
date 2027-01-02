using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace PoorMansText;

// Die Dateifreigabe verhindert Schreib- und Löschzugriffe nur während eines
// Lesevorgangs. Die Kennung bindet spätere Ausschnitte an denselben Stand.
internal readonly record struct PreviewFileVersion(ulong Volume, ulong IdLow, ulong IdHigh,
    long Length, long WriteTime, long ChangeTime);

internal static class PreviewFile
{
    internal static FileStream Open(string path)
    {
        const uint genericRead = 0x80000000, readOnlySharing = 1, openExisting = 3;
        const uint openReparsePoint = 0x00200000, randomAccess = 0x10000000;
        var handle = CreateFileW(path, genericRead, readOnlySharing, IntPtr.Zero,
            openExisting, openReparsePoint | randomAccess, IntPtr.Zero);
        if (handle.IsInvalid)
        {
            var error = Marshal.GetLastWin32Error();
            handle.Dispose();
            throw new IOException("Could not open the Markdown file.", new Win32Exception(error));
        }
        try
        {
            if (GetFileType(handle) != 1)
                throw new IOException("The Markdown preview requires a regular file.");
            return new FileStream(handle, FileAccess.Read);
        }
        catch
        {
            handle.Dispose();
            throw;
        }
    }

    internal static PreviewFileVersion Version(FileStream stream)
    {
        const int fileBasicInfo = 0, fileIdInfo = 18;
        if (!GetBasicInfo(stream.SafeFileHandle, fileBasicInfo, out var basic, Marshal.SizeOf<BasicInfo>())
            || (basic.Attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint | FileAttributes.Device)) != 0
            || !GetFileInformationByHandle(stream.SafeFileHandle, out var legacy) || legacy.LinkCount != 1)
            throw new IOException("The Markdown preview requires an identifiable regular file.");
        if (GetIdInfo(stream.SafeFileHandle, fileIdInfo, out var id, Marshal.SizeOf<IdInfo>()))
            return new(id.Volume, id.Low, id.High, stream.Length, basic.LastWriteTime, basic.ChangeTime);
        ulong index = ((ulong)legacy.IdHigh << 32) | legacy.IdLow;
        if (index == 0)
            throw new IOException("The Markdown file identity is unavailable.");
        return new(legacy.Volume, index, 0, stream.Length, basic.LastWriteTime, basic.ChangeTime);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct BasicInfo
    {
        public long CreationTime, LastAccessTime, LastWriteTime, ChangeTime;
        public FileAttributes Attributes;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IdInfo { public ulong Volume, Low, High; }

    [StructLayout(LayoutKind.Sequential)]
    private struct LegacyInfo
    {
        public uint Attributes, CreatedLow, CreatedHigh, AccessedLow, AccessedHigh, WrittenLow, WrittenHigh;
        public uint Volume, LengthHigh, LengthLow, LinkCount, IdHigh, IdLow;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(string path, uint access, uint sharing,
        IntPtr security, uint creation, uint flags, IntPtr template);
    [DllImport("kernel32.dll", ExactSpelling = true)]
    private static extern uint GetFileType(SafeFileHandle file);
    [DllImport("kernel32.dll", EntryPoint = "GetFileInformationByHandleEx", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetBasicInfo(SafeFileHandle file, int kind, out BasicInfo info, int capacity);
    [DllImport("kernel32.dll", EntryPoint = "GetFileInformationByHandleEx", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetIdInfo(SafeFileHandle file, int kind, out IdInfo info, int capacity);
    [DllImport("kernel32.dll", ExactSpelling = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle file, out LegacyInfo info);
}
