// Entpackt die DLLs aus dem Laufzeitbaustein des installierten Windows-SDKs.
// Die MSI-Datenbank wird ausschließlich lesend geöffnet. Weder eine
// Installation noch ein Wechsel der systemweiten Swift-Version ist nötig.
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

internal static class Program
{
    private static void Main(string[] args)
    {
        if (args.Length != 2 || !OperatingSystem.IsWindows())
            throw new ArgumentException("SwiftRedist requires a local Swift .msm and an empty destination on Windows.");
        string source = Path.GetFullPath(args[0]);
        string target = Path.GetFullPath(args[1]);
        if (!Path.GetFileName(source).Equals("rtl.shared.amd64.msm", StringComparison.OrdinalIgnoreCase)
            && !Path.GetFileName(source).Equals("rtl.shared.arm64.msm", StringComparison.OrdinalIgnoreCase))
            throw new ArgumentException("Expected shared Swift runtime module.");
        if (Directory.Exists(target) || File.Exists(target))
            throw new IOException("Destination exists.");
        Directory.CreateDirectory(target);
        string work = Directory.CreateTempSubdirectory("pmt-redist-").FullName;
        try
        {
            string cab = Path.Combine(work, "swift.cab");
            var files = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            Check(MsiOpenDatabaseW(source, IntPtr.Zero, out uint db));
            try
            {
                Query(db, "SELECT `File`, `FileName` FROM `File`", row =>
                {
                    var id = Name(Field(row, 1));
                    var file = Name(Field(row, 2).Split('|')[^1]);
                    if (file.EndsWith(".dll", StringComparison.OrdinalIgnoreCase))
                        files.Add(id, file);
                });
                Query(db, "SELECT `Data` FROM `_Streams` WHERE `Name`='MergeModule.CABinet'", row =>
                {
                    using var output = new FileStream(cab, FileMode.CreateNew, FileAccess.Write);
                    byte[] buffer = new byte[65536];
                    for (;;)
                    {
                        uint size = (uint)buffer.Length;
                        Check(MsiRecordReadStream(row, 1, buffer, ref size));
                        if (size == 0) break;
                        output.Write(buffer, 0, (int)size);
                    }
                });
            }
            finally { MsiCloseHandle(db); }
            var expand = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "expand.exe"))
            {
                UseShellExecute = false, ArgumentList = { "-F:*", cab, work }
            };
            using var child = Process.Start(expand) ?? throw new IOException("Cannot start expand.exe.");
            child.WaitForExit();
            if (child.ExitCode != 0) throw new IOException("Swift runtime extraction failed.");
            foreach (var (id, file) in files)
                File.Copy(Path.Combine(work, id), Path.Combine(target, file));
            if (!File.Exists(Path.Combine(target, "swiftCore.dll")))
                throw new InvalidDataException("Missing Swift runtime.");
        }
        finally { Directory.Delete(work, recursive: true); }
    }

    private static string Name(string value)
    {
        if (value is "" or "." or ".." || value.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0
            || value.EndsWith(' ') || value.EndsWith('.'))
            throw new InvalidDataException("Invalid name in runtime package.");
        return value;
    }

    private static string Field(uint row, uint field)
    {
        var buffer = new StringBuilder(1024);
        uint size = (uint)buffer.Capacity;
        Check(MsiRecordGetStringW(row, field, buffer, ref size));
        return buffer.ToString();
    }

    private static void Query(uint db, string query, Action<uint> process)
    {
        Check(MsiDatabaseOpenViewW(db, query, out uint view));
        try
        {
            Check(MsiViewExecute(view, 0));
            for (;;)
            {
                uint status = MsiViewFetch(view, out uint row);
                if (status == 259) break; // ERROR_NO_MORE_ITEMS
                Check(status);
                try { process(row); }
                finally { MsiCloseHandle(row); }
            }
        }
        finally { MsiCloseHandle(view); }
    }

    private static void Check(uint status)
    {
        if (status != 0) throw new Win32Exception((int)status);
    }

    [DllImport("msi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern uint MsiOpenDatabaseW(string file, IntPtr mode, out uint db);
    [DllImport("msi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern uint MsiDatabaseOpenViewW(uint db, string query, out uint view);
    [DllImport("msi.dll")] private static extern uint MsiViewExecute(uint view, uint row);
    [DllImport("msi.dll")] private static extern uint MsiViewFetch(uint view, out uint row);
    [DllImport("msi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern uint MsiRecordGetStringW(uint row, uint field, StringBuilder value, ref uint length);
    [DllImport("msi.dll")] private static extern uint MsiRecordReadStream(uint row, uint field, [Out] byte[] value, ref uint length);
    [DllImport("msi.dll")] private static extern uint MsiCloseHandle(uint handle);
}
