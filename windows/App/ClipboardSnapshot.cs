using System.Buffers.Binary;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;

namespace PoorMansText;

internal sealed class ClipboardSnapshot
{
    internal const int MaximumBytes = 64 * 1024 * 1024;
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);
    private static readonly SemaphoreSlim Reader = new(1, 1);
    private const uint FileDrop = 15;
    private const uint Tiff = 6;
    private const uint UnicodeText = 13;
    private const uint AnsiText = 1;
    private const uint OemText = 7;

    private sealed record Format(string Extension, bool Image, string[] Names, uint Standard = 0);
    private static readonly Format LiteralText = new("txt", false, [], UnicodeText);
    private static readonly UnicodeEncoding StrictUtf16 = new(false, false, true);
    private static readonly Format[] Formats =
    [
        new("rtfd", false, ["com.apple.flat-rtfd", "com.apple.rtfd", "NeXT RTFD pasteboard type", "RTFD"]),
        new("rtf", false, ["Rich Text Format", "text/rtf", "application/rtf"]),
        new("html", false, ["HTML Format", "text/html"]),
        new("png", true, ["PNG", "image/png", "image/x-png"]),
        new("tiff", true, ["TIFF", "image/tiff"], Tiff),
        new("jpg", true, ["JPEG", "JFIF", "image/jpeg"]),
        new("heic", true, ["HEIC", "image/heic", "image/heif"]),
        new("gif", true, ["GIF", "image/gif"]),
        new("bmp", true, ["BMP", "image/bmp", "image/x-ms-bmp"]),
        new("webp", true, ["WebP", "image/webp"]),
    ];

    private readonly Format format;
    private readonly byte[] bytes;
    private readonly ClipboardRtfd.Entry[]? package;

    private ClipboardSnapshot(Format format, byte[] bytes, ClipboardRtfd.Entry[]? package = null)
    {
        this.format = format;
        this.bytes = bytes;
        this.package = package;
    }

    internal bool IsImage => format.Image;
    internal bool IsLiteralText => format == LiteralText;
    internal string FileName => (IsImage ? "Clipboard Image." : "Clipboard Text.") + format.Extension;

    internal static async Task<ClipboardSnapshot> ReadAsync(CancellationToken cancellation, bool literal = false)
    {
        if (!await Reader.WaitAsync(0, cancellation))
            throw new ClipboardReadException(ClipboardProblem.Busy);
        return await Task.Run(() =>
        {
            try { return Read(literal); }
            finally { Reader.Release(); }
        }).WaitAsync(TimeSpan.FromSeconds(10), cancellation);
    }

    private static ClipboardSnapshot Read(bool literal)
    {
        uint before = GetClipboardSequenceNumber();
        if (!OpenClipboard(IntPtr.Zero))
            throw new ClipboardReadException(ClipboardProblem.Busy);
        ClipboardSnapshot snapshot;
        uint captured;
        try
        {
            if (before != GetClipboardSequenceNumber())
                throw new ClipboardReadException(ClipboardProblem.Changed);
            IntPtr owner = GetClipboardOwner();
            var advertised = EnumerateFormats();
            if (HasMultipleFiles(advertised))
                throw new ClipboardReadException(ClipboardProblem.Multiple);

            snapshot = literal ? ReadLiteral(advertised, ReadBytes) : ReadPreferred(advertised, ReadBytes);
            // Ein verzögerter Anbieter darf sein angekündigtes Format beim
            // Abruf materialisieren. Andere Prozesse können während des
            // geöffneten Clipboard-Handles keinen neuen Inhalt hinterlegen.
            captured = GetClipboardSequenceNumber();
            if (owner != GetClipboardOwner())
                throw new ClipboardReadException(ClipboardProblem.Changed);
        }
        finally { CloseClipboard(); }
        if (captured != GetClipboardSequenceNumber())
            throw new ClipboardReadException(ClipboardProblem.Changed);
        return snapshot;
    }

    private static Dictionary<uint, string> EnumerateFormats()
    {
        var formats = new Dictionary<uint, string>();
        var name = new StringBuilder(256);
        for (uint id = EnumClipboardFormats(0); id != 0; id = EnumClipboardFormats(id))
        {
            name.Clear();
            if (id >= 0xc000)
                _ = GetClipboardFormatName(id, name, name.Capacity);
            formats.Add(id, name.ToString());
        }
        if (Marshal.GetLastPInvokeError() != 0)
            throw new ClipboardReadException(ClipboardProblem.Invalid);
        return formats;
    }

    private static bool HasMultipleFiles(Dictionary<uint, string> formats)
    {
        if (formats.ContainsKey(FileDrop))
        {
            IntPtr drop = GetClipboardData(FileDrop);
            if (drop != IntPtr.Zero && DragQueryFile(drop, uint.MaxValue, IntPtr.Zero, 0) > 1)
                return true;
        }
        uint group = FindNamed(formats, "FileGroupDescriptorW", "FileGroupDescriptor");
        if (group == 0)
            return false;
        IntPtr data = GetClipboardData(group);
        if (data == IntPtr.Zero || GlobalSize(data) < sizeof(uint))
            return false;
        IntPtr pointer = GlobalLock(data);
        if (pointer == IntPtr.Zero)
            return false;
        try { return unchecked((uint)Marshal.ReadInt32(pointer)) > 1; }
        finally { GlobalUnlock(data); }
    }

    internal static ClipboardSnapshot ReadPreferred(Dictionary<uint, string> advertised, Func<uint, byte[]> readBytes)
    {
        if (advertised.Count == 0)
            throw new ClipboardReadException(ClipboardProblem.Empty);
        foreach (var format in Formats)
        {
            uint id = FindNamed(advertised, format.Names);
            if (id == 0 && format.Standard != 0 && advertised.ContainsKey(format.Standard))
                id = format.Standard;
            if (id == 0)
                continue;
            byte[] data = readBytes(id);
            if (format.Extension == "rtfd")
                return new ClipboardSnapshot(format, data, ClipboardRtfd.Parse(data));
            if (format.Image)
            {
                if (!MatchesImage(format.Extension, data))
                    throw new ClipboardReadException(ClipboardProblem.InvalidImage);
            }
            else if (format.Extension == "html")
                data = ExtractHtml(data);
            else
                data = ValidateRtf(data);
            return new ClipboardSnapshot(format, data);
        }
        if (!advertised.ContainsKey(FileDrop)
            && (advertised.ContainsKey(UnicodeText) || advertised.ContainsKey(AnsiText) || advertised.ContainsKey(OemText)))
            throw new ClipboardReadException(ClipboardProblem.PlainText);
        throw new ClipboardReadException(ClipboardProblem.Unsupported);
    }

    internal static ClipboardSnapshot ReadLiteral(Dictionary<uint, string> advertised, Func<uint, byte[]> readBytes)
    {
        if (!advertised.ContainsKey(UnicodeText))
            throw new ClipboardReadException(ClipboardProblem.NoLiteralText);
        var bytes = readBytes(UnicodeText);
        for (int end = 0; end + 1 < bytes.Length; end += 2)
        {
            if (BinaryPrimitives.ReadUInt16LittleEndian(bytes.AsSpan(end, 2)) != 0)
                continue;
            try
            {
                var text = StrictUtf16.GetString(bytes, 0, end);
                if (StrictUtf8.GetByteCount(text) > MaximumBytes)
                    throw new ClipboardReadException(ClipboardProblem.TooLarge);
                return new ClipboardSnapshot(LiteralText, StrictUtf8.GetBytes(text));
            }
            catch (DecoderFallbackException)
            {
                throw new ClipboardReadException(ClipboardProblem.Invalid);
            }
        }
        throw new ClipboardReadException(ClipboardProblem.Invalid);
    }

    private static uint FindNamed(Dictionary<uint, string> formats, params string[] aliases)
    {
        foreach (string alias in aliases)
            foreach ((uint id, string name) in formats)
                if (name.Equals(alias, StringComparison.OrdinalIgnoreCase))
                    return id;
        return 0;
    }

    private static byte[] ReadBytes(uint id)
    {
        IntPtr data = GetClipboardData(id);
        if (data == IntPtr.Zero)
            throw new ClipboardReadException(ClipboardProblem.Invalid);
        nuint size = GlobalSize(data);
        if (size > MaximumBytes)
            throw new ClipboardReadException(ClipboardProblem.TooLarge);
        if (size == 0)
            throw new ClipboardReadException(ClipboardProblem.Invalid);
        IntPtr pointer = GlobalLock(data);
        if (pointer == IntPtr.Zero)
            throw new ClipboardReadException(ClipboardProblem.Invalid);
        try
        {
            var bytes = GC.AllocateUninitializedArray<byte>((int)size);
            Marshal.Copy(pointer, bytes, 0, bytes.Length);
            return bytes;
        }
        finally { GlobalUnlock(data); }
    }

    private static byte[] ValidateRtf(byte[] source)
    {
        int length = source.AsSpan().TrimEnd((byte)0).Length;
        if (!source.AsSpan(0, length).StartsWith(@"{\rtf"u8))
            throw new ClipboardReadException(ClipboardProblem.Invalid);
        return length == source.Length ? source : source[..length];
    }

    internal static byte[] ExtractHtml(byte[] source)
    {
        var bytes = source.AsSpan().TrimEnd((byte)0);
        if (bytes.StartsWith("Version:"u8))
        {
            // CF_HTML kodiert Positionen in UTF-8-Bytes und nicht in UTF-16.
            // SourceURL ist Begleitinformation und bleibt außerhalb der Kopie.
            var header = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            int inspected = 0;
            while (inspected < Math.Min(bytes.Length, 8 * 1024))
            {
                var rest = bytes[inspected..Math.Min(bytes.Length, 8 * 1024)];
                int newline = rest.IndexOf((byte)'\n');
                if (newline < 0 || rest[0] == '<')
                    break;
                string line = Encoding.ASCII.GetString(rest[..newline]).TrimEnd('\r');
                inspected += newline + 1;
                int colon = line.IndexOf(':');
                if (colon < 1)
                    break;
                string key = line[..colon];
                if (key is "StartHTML" or "EndHTML" or "StartFragment" or "EndFragment")
                {
                    if (!int.TryParse(line.AsSpan(colon + 1), NumberStyles.Integer,
                            CultureInfo.InvariantCulture, out int offset)
                        || !header.TryAdd(key, offset))
                        throw new ClipboardReadException(ClipboardProblem.Invalid);
                }
                if (header.TryGetValue("StartHTML", out int htmlStart) && htmlStart >= 0 && inspected >= htmlStart)
                    break;
            }
            if (!header.TryGetValue("StartHTML", out int contextStart)
                || !header.TryGetValue("EndHTML", out int contextEnd)
                || !header.TryGetValue("StartFragment", out int start)
                || !header.TryGetValue("EndFragment", out int end)
                || start < inspected || end <= start || end > bytes.Length
                || (contextStart != -1 || contextEnd != -1)
                    && (contextStart < inspected || contextStart > start || contextEnd < end || contextEnd > bytes.Length))
                throw new ClipboardReadException(ClipboardProblem.Invalid);
            bytes = bytes[start..end];
        }
        else
        {
            var beginning = bytes.StartsWith(new byte[] { 0xef, 0xbb, 0xbf }) ? bytes[3..] : bytes;
            int first = 0;
            while (first < beginning.Length && beginning[first] is (byte)' ' or (byte)'\t' or (byte)'\r' or (byte)'\n')
                first++;
            if (first == beginning.Length || beginning[first] != '<')
                throw new ClipboardReadException(ClipboardProblem.Invalid);
        }
        try
        {
            if (bytes.IsEmpty || bytes.Contains((byte)0))
                throw new ClipboardReadException(ClipboardProblem.Invalid);
            _ = StrictUtf8.GetCharCount(bytes);
            return bytes.ToArray();
        }
        catch (DecoderFallbackException)
        {
            throw new ClipboardReadException(ClipboardProblem.Invalid);
        }
    }

    private static bool MatchesImage(string format, ReadOnlySpan<byte> data) => format switch
    {
        "png" => data.StartsWith(new byte[] { 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a }),
        "tiff" => data.StartsWith("II*\0"u8) || data.StartsWith("MM\0*"u8),
        "jpg" => data.StartsWith(new byte[] { 0xff, 0xd8, 0xff }),
        "heic" => HasHeicBrand(data),
        "gif" => data.StartsWith("GIF87a"u8) || data.StartsWith("GIF89a"u8),
        "bmp" => data.StartsWith("BM"u8),
        "webp" => data.Length >= 12 && data.StartsWith("RIFF"u8) && data[8..].StartsWith("WEBP"u8),
        _ => false,
    };

    private static bool HasHeicBrand(ReadOnlySpan<byte> data)
    {
        if (data.Length < 16 || !data[4..8].SequenceEqual("ftyp"u8))
            return false;
        uint length = BinaryPrimitives.ReadUInt32BigEndian(data);
        if (length < 16 || length > data.Length)
            return false;
        static bool IsBrand(ReadOnlySpan<byte> value) =>
            value.SequenceEqual("heic"u8) || value.SequenceEqual("heix"u8) || value.SequenceEqual("hevc"u8)
            || value.SequenceEqual("hevx"u8) || value.SequenceEqual("mif1"u8) || value.SequenceEqual("msf1"u8);
        if (IsBrand(data[8..12]))
            return true;
        for (int position = 16; position <= length - 4; position += 4)
            if (IsBrand(data.Slice(position, 4)))
                return true;
        return false;
    }

    internal async Task<string> MaterializeAsync(ClipboardDirectory directory, CancellationToken cancellation)
    {
        string filename = Path.Combine(directory.Path, FileName);
        if (package == null)
            await WriteFileAsync(filename, bytes, cancellation);
        else
        {
            Directory.CreateDirectory(filename);
            foreach (var entry in package)
                await WriteFileAsync(Path.Combine(filename, entry.Name), entry.Bytes, cancellation);
        }
        return filename;
    }

    private static async Task WriteFileAsync(string path, ReadOnlyMemory<byte> contents, CancellationToken cancellation)
    {
        cancellation.ThrowIfCancellationRequested();
        await using var stream = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None,
            64 * 1024, FileOptions.Asynchronous | FileOptions.SequentialScan);
        await stream.WriteAsync(contents, cancellation);
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool OpenClipboard(IntPtr window);
    [DllImport("user32.dll")]
    private static extern bool CloseClipboard();
    [DllImport("user32.dll")]
    private static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")]
    private static extern IntPtr GetClipboardOwner();
    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint EnumClipboardFormats(uint previous);
    [DllImport("user32.dll", EntryPoint = "GetClipboardFormatNameW", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int GetClipboardFormatName(uint id, StringBuilder name, int maximum);
    [DllImport("user32.dll")]
    private static extern IntPtr GetClipboardData(uint id);
    [DllImport("kernel32.dll")]
    private static extern nuint GlobalSize(IntPtr data);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GlobalLock(IntPtr data);
    [DllImport("kernel32.dll")]
    private static extern bool GlobalUnlock(IntPtr data);
    [DllImport("shell32.dll", EntryPoint = "DragQueryFileW", ExactSpelling = true)]
    private static extern uint DragQueryFile(IntPtr drop, uint index, IntPtr name, uint capacity);
}

internal enum ClipboardProblem { Busy, Empty, Multiple, Changed, TooLarge, PlainText, NoLiteralText, Unsupported, FlatRtfd, Invalid, InvalidImage }

internal sealed class ClipboardReadException(ClipboardProblem problem) : IOException
{
    internal ClipboardProblem Problem { get; } = problem;
}

internal sealed class ClipboardDirectory : IDisposable
{
    internal string Path { get; }

    internal ClipboardDirectory()
    {
        string parent = System.IO.Path.TrimEndingDirectorySeparator(System.IO.Path.GetTempPath());
        RequireLocalPath(parent, directory: true);
        Path = System.IO.Path.Combine(parent, $"PMT-Clipboard-{Guid.NewGuid():N}");
        using var owner = WindowsIdentity.GetCurrent();
        var sid = owner.User ?? throw new IOException("The current user does not have a Windows SID.");
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        foreach (var principal in new[] { sid, new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null) })
            security.AddAccessRule(new FileSystemAccessRule(principal, FileSystemRights.FullControl,
                InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None,
                AccessControlType.Allow));
        new DirectoryInfo(Path).Create(security);
    }

    internal static void RequireLocalPath(string path, bool directory)
    {
        string full = System.IO.Path.GetFullPath(path);
        string? root = System.IO.Path.GetPathRoot(full);
        if (root == null || root.Length != 3 || root[1] != ':' || new DriveInfo(root).DriveType != DriveType.Fixed)
            throw new IOException("A local fixed drive is required for clipboard conversion.");
        string current = root;
        string[] components = full[root.Length..].Split(System.IO.Path.DirectorySeparatorChar,
            StringSplitOptions.RemoveEmptyEntries);
        foreach (string component in components)
        {
            current = System.IO.Path.Combine(current, component);
            FileAttributes attributes = File.GetAttributes(current);
            if ((attributes & (FileAttributes.ReparsePoint | FileAttributes.Offline | FileAttributes.Device)) != 0)
                throw new IOException("Clipboard conversion cannot use redirected or offline paths.");
        }
        bool isDirectory = (File.GetAttributes(full) & FileAttributes.Directory) != 0;
        if (isDirectory != directory)
            throw new IOException("The clipboard conversion path has an unexpected file type.");
    }

    public void Dispose()
    {
        try { Directory.Delete(Path, recursive: true); }
        catch (IOException error) { System.Diagnostics.Trace.TraceWarning(error.Message); }
        catch (UnauthorizedAccessException error) { System.Diagnostics.Trace.TraceWarning(error.Message); }
    }
}
