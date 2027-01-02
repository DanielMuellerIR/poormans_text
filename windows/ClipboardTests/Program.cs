using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows;
using PoorMansText;

// Standardmäßig nur WPF-Datenobjekte prüfen. Den Win32-Rundlauf nur in
// einer eigenen nichtinteraktiven Prüfsitzung mit leerer Zwischenablage ausführen.
internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        Expect(ClipboardProblem.Empty);
        Expect(ClipboardProblem.PlainText, (DataFormats.UnicodeText, "Plain text"u8.ToArray()));
        VerifyLiteralText();
        Expect(ClipboardProblem.Unsupported, (DataFormats.FileDrop, "path"u8.ToArray()));
        var rtf = "{\\rtf1\\ansi Probe}"u8.ToArray();
        var html = "<html><body>Überblick</body></html>"u8.ToArray();
        var png = Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=");
        Verify(".rtf", rtf, ("PNG", png), (DataFormats.Html, html), (DataFormats.Rtf, rtf));
        Verify(".html", html, ("PNG", png), (DataFormats.Html, html));
        Verify(".png", png, ("PNG", png));
        Expect(ClipboardProblem.Invalid, ("PNG", png), (DataFormats.Rtf, "broken"u8.ToArray()));
        Expect(ClipboardProblem.InvalidImage, ("PNG", "broken"u8.ToArray()));
        Expect(ClipboardProblem.FlatRtfd, ("RTFD", "bad"u8.ToArray()), (DataFormats.Rtf, rtf));
        if (args is ["--isolated-session"])
        {
            VerifySession(png);
        }
        else if (args.Length == 1)
        {
            using var folder = new ClipboardDirectory();
            var snapshot = Read(("com.apple.flat-rtfd", File.ReadAllBytes(args[0])), (DataFormats.Rtf, rtf));
            string path = snapshot.MaterializeAsync(folder, default).GetAwaiter().GetResult();
            if (!File.Exists(Path.Combine(path, "TXT.rtf")) || File.ReadAllText(Path.Combine(path, "probe.txt")) != "PMT_ATTACHMENT")
                throw new InvalidDataException("RTFD attachment");
            Console.WriteLine("macOS RTFD attachment OK");
        }
        Console.WriteLine("WPF clipboard formats, priority and invalid data OK");
    }

    [DllImport("user32.dll")] private static extern IntPtr GetProcessWindowStation();
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern bool GetUserObjectInformation(IntPtr handle, int index, StringBuilder value, int bytes, out int needed);
    [DllImport("user32.dll", SetLastError = true)] private static extern int CountClipboardFormats();

    private static void VerifySession(byte[] png)
    {
        var name = new StringBuilder(256);
        if (Process.GetCurrentProcess().SessionId != 0 || Environment.UserInteractive ||
            !GetUserObjectInformation(GetProcessWindowStation(), 2, name, name.Capacity * 2, out _) ||
            !name.ToString().StartsWith("Service-", StringComparison.OrdinalIgnoreCase) ||
            CountClipboardFormats() != 0 || Marshal.GetLastPInvokeError() != 0)
            throw new InvalidOperationException("Expected an empty, isolated service window station.");

        try
        {
            var samples = new[]
            {
                (TextDataFormat.Rtf, @"{\rtf1\ansi Win32RoundTrip}", ".rtf"),
                (TextDataFormat.Html, "<p>Grüße aus Köln</p>", ".html"),
            };
            foreach (var (format, value, extension) in samples)
            {
                Clipboard.SetText(value, format);
                var snapshot = ClipboardSnapshot.ReadAsync(default).GetAwaiter().GetResult();
                using var directory = new ClipboardDirectory();
                string path = snapshot.MaterializeAsync(directory, default).GetAwaiter().GetResult();
                if (Path.GetExtension(path) != extension || File.ReadAllText(path, Encoding.UTF8) != value)
                    throw new InvalidDataException("Win32 " + extension);
                Console.WriteLine("Win32 " + extension + " OK");
            }

            var data = new DataObject();
            using var source = new MemoryStream(png, writable: false);
            data.SetData("PNG", source, false);
            Clipboard.SetDataObject(data, true);
            var image = ClipboardSnapshot.ReadAsync(default).GetAwaiter().GetResult();
            using var output = new ClipboardDirectory();
            string filename = image.MaterializeAsync(output, default).GetAwaiter().GetResult();
            if (!File.ReadAllBytes(filename).AsSpan().SequenceEqual(png))
                throw new InvalidDataException("Win32 PNG bytes");
            Console.WriteLine("Win32 PNG OK");
        }
        finally { Clipboard.Clear(); }
    }

    private static void VerifyLiteralText()
    {
        string literal = "# Das ist keine Überschrift\r\n[Link](https://example.invalid) 😃\r\n";
        var data = new DataObject();
        data.SetData(DataFormats.UnicodeText, Encoding.Unicode.GetBytes(literal + '\0'), false);
        data.SetData(DataFormats.Html, "<b>Formatted</b>"u8.ToArray(), false);
        var advertised = data.GetFormats(false).ToDictionary(name => (uint)DataFormats.GetDataFormat(name).Id);
        using var directory = new ClipboardDirectory();
        var snapshot = ClipboardSnapshot.ReadLiteral(advertised, id => (byte[])data.GetData(advertised[id], false)!);
        string path = snapshot.MaterializeAsync(directory, default).GetAwaiter().GetResult();
        if (!snapshot.IsLiteralText || Path.GetExtension(path) != ".txt"
            || !File.ReadAllBytes(path).AsSpan().SequenceEqual(Encoding.UTF8.GetBytes(literal)))
            throw new InvalidDataException("Literal text bytes");
    }

    private static ClipboardSnapshot Read(params (string Name, byte[] Bytes)[] items)
    {
        var data = new DataObject();
        foreach (var item in items)
            data.SetData(item.Name, item.Bytes, false);
        var advertised = data.GetFormats(false).ToDictionary(name => (uint)DataFormats.GetDataFormat(name).Id);
        return ClipboardSnapshot.ReadPreferred(advertised, id => (byte[])data.GetData(advertised[id], false)!);
    }

    private static void Verify(string extension, byte[] expected, params (string, byte[])[] items)
    {
        var item = Read(items);
        using var directory = new ClipboardDirectory();
        string path = item.MaterializeAsync(directory, default).GetAwaiter().GetResult();
        if (Path.GetExtension(path) != extension || !File.ReadAllBytes(path).AsSpan().SequenceEqual(expected))
            throw new InvalidDataException(extension);
    }

    private static void Expect(ClipboardProblem expected, params (string, byte[])[] items)
    {
        try { Read(items); }
        catch (ClipboardReadException ex) when (ex.Problem == expected) { return; }
        throw new InvalidDataException(expected.ToString());
    }
}
