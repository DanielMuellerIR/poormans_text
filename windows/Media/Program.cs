using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;

internal static class Program
{
    internal const int MaximumPages = 1000;
    internal const int MaximumSourceBytes = 1024 * 1024 * 1024;
    internal const int MaximumPageJsonBytes = 16 * 1024 * 1024;
    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };

    [STAThread]
    private static int Main(string[] args)
    {
        Console.OutputEncoding = new UTF8Encoding(false);
        try
        {
            object response = args switch
            {
                ["probe", "image"] => Raster.Probe(),
                ["probe", "pdf"] => Pdf.Probe(),
                ["pdf-attachment", var source] => Pdf.ValidateAttachment(source),
                ["pdf-info", var source, var limit] => WithPdf(source, pdf => pdf.Inspect(Index(limit, 500))),
                ["pdf-text", var source, var indexFile] => WithPdf(source, pdf => pdf.Extract(ReadIndices(indexFile), false)),
                ["pdf-receipt", var source] => WithPdf(source, pdf => pdf.Extract(null, true)),
                ["pdf-receipt", var source, var page] => WithPdf(source, pdf => pdf.Extract([Index(page, MaximumPages)], true)),
                ["pdf-render", var source, var page, var mode] => WithPdf(source, pdf => pdf.Render(Index(page, MaximumPages), Preview(mode))),
                ["image-info", var source] => Raster.Inspect(source),
                ["image-render", var source, var frame, var mode] => Raster.Render(source, Index(frame, MaximumPages), Preview(mode)),
                _ => throw new InvalidDataException("Invalid media helper command.")
            };
            Console.WriteLine(JsonSerializer.Serialize(response, JsonOptions));
            return 0;
        }
        catch (Pdf.Encrypted)
        {
            Console.Error.WriteLine("Password-protected PDFs are unsupported.");
            return 65;
        }
        catch (Exception error) when (error is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            Console.Error.WriteLine("The matching local PDFium library is unavailable.");
            return 69;
        }
        catch (Exception error) when (error is InvalidDataException or NotSupportedException or System.IO.FileFormatException or ArgumentException or OverflowException)
        {
            Console.Error.WriteLine(error is InvalidDataException ? error.Message : "Unsupported or damaged media.");
            return 65;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or OutOfMemoryException)
        {
            Console.Error.WriteLine("The media operation exceeded local resources or could not access its private files.");
            return 74;
        }
        catch (Exception)
        {
            Console.Error.WriteLine("The local media decoder failed.");
            return 65;
        }
    }

    private static T WithPdf<T>(string source, Func<Pdf, T> action)
    {
        using var pdf = new Pdf(source);
        return action(pdf);
    }

    internal static FileStream OpenLocalSnapshot(string path, long maximumBytes = MaximumSourceBytes)
    {
        // Der Kern übergibt ausschließlich selbst erzeugte Snapshots. Auch ein
        // direkter Aufruf darf keine Freigaben, Geräte oder Alternativdatenströme öffnen.
        if (path.Length < 4 || path[1] != ':' || !char.IsAsciiLetter(path[0])
            || path[2] is not ('\\' or '/') || path.AsSpan(2).Contains(':'))
            throw new InvalidDataException("A local snapshot path is required.");
        string root = Path.GetPathRoot(path)!;
        if (new DriveInfo(root).DriveType is not (DriveType.Fixed or DriveType.Removable or DriveType.Ram))
            throw new InvalidDataException("A local snapshot volume is required.");
        var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        if (file.Length > 0 && file.Length <= maximumBytes) return file;
        file.Dispose();
        throw new InvalidDataException("The source exceeds its size limit or is empty.");
    }

    private static int Index(string value, int maximum) =>
        int.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out int index)
            && index >= 1 && index <= maximum
            ? index : throw new InvalidDataException("The requested index is outside the supported range.");

    private static bool Preview(string mode) => mode switch
    {
        "preview" => true,
        "ocr" => false,
        _ => throw new InvalidDataException("Invalid raster rendering mode.")
    };

    private static int[] ReadIndices(string path)
    {
        using var file = OpenLocalSnapshot(path, 8192);
        int[]? indices = JsonSerializer.Deserialize<int[]>(file);
        if (indices is null || indices.Length is < 1 or > MaximumPages || indices.Distinct().Count() != indices.Length)
            throw new InvalidDataException("Invalid PDF page selection.");
        return indices;
    }

    internal static int WritePage<T>(string kind, int page, T result, int remainingBytes)
    {
        // Ausgaben entstehen ausschließlich unter fest vorgegebenen Namen im
        // privaten Arbeitsverzeichnis des Aufrufers.
        byte[] bytes = JsonSerializer.SerializeToUtf8Bytes(result, JsonOptions);
        if (bytes.Length > Math.Min(MaximumPageJsonBytes, remainingBytes))
            throw new InvalidDataException("PDF output exceeds the geometry size limit.");
        using var file = new FileStream($"{kind}-{page}.json", FileMode.CreateNew);
        file.Write(bytes);
        return bytes.Length;
    }
}

internal sealed record Box(double X, double Y, double Width, double Height)
{
    internal double Right => X + Width;
    internal double Top => Y + Height;

    internal static Box Enclosing(Box first, Box second)
    {
        double x = Math.Min(first.X, second.X);
        double y = Math.Min(first.Y, second.Y);
        return new Box(x, y, Math.Max(first.Right, second.Right) - x, Math.Max(first.Top, second.Top) - y);
    }

    internal Box DividedBy(double divisor) => new(X / divisor, Y / divisor, Width / divisor, Height / divisor);
}

internal sealed record Dimensions(int Width, int Height);
internal sealed record RasterResult(int Index, int Count, int Width, int Height, bool Downscaled);
