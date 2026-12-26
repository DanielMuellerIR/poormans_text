using System.Buffers.Binary;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

internal static class Raster
{
    private const int MaximumPixels = 64_000_000;
    private const int MaximumGifCanvasPixels = 16_000_000;
    private const long MaximumFramePixels = 128_000_000;
    private const int MaximumPngBytes = 64 * 1024 * 1024;

    private sealed record ImageInfo(string FileExtension, int Width, int Height, int FrameCount);
    private sealed record GifCanvas(Dimensions Dimensions, uint Background);
    private sealed record GifFrame(BitmapFrame Image, int Left, int Top, int Disposal, bool Transparent);

    internal static object Probe()
    {
        var bitmap = BitmapSource.Create(1, 1, 96, 96, PixelFormats.Bgr32, null, new byte[4], 4);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(bitmap));
        using var buffer = new MemoryStream();
        encoder.Save(buffer);
        // Eine Registrierung allein sagt insbesondere bei HEIC nichts über
        // die Verfügbarkeit des nötigen Videocodecs. Beide Dateien enthalten
        // je eine lokal erzeugte, einfarbige Fläche von 16 × 16 Pixeln.
        string[] optionalImageFormats = new[] { "heic", "webp" }.Where(CanDecode).ToArray();
        return new { Version = 1, OptionalImageFormats = optionalImageFormats };
    }

    private static bool CanDecode(string format)
    {
        using Stream? input = typeof(Raster).Assembly.GetManifestResourceStream($"optional.{format}");
        if (input is null) return false;
        using var buffer = new MemoryStream();
        input.CopyTo(buffer);
        buffer.Position = 0;
        try
        {
            BitmapDecoder decoder = Decode(buffer, format);
            if (decoder.Frames.Count != 1) return false;
            var frame = decoder.Frames[0];
            return frame.PixelWidth == 16 && frame.PixelHeight == 16 && DecodePixels(frame).Length == 1024;
        }
        catch (Exception error) when (error is FileFormatException or NotSupportedException or System.Runtime.InteropServices.COMException)
        {
            return false;
        }
    }

    internal static object Inspect(string source)
    {
        using var file = Program.OpenLocalSnapshot(source);
        string format = Signature(file);
        BitmapDecoder decoder = Decode(file, format);
        int count = FrameCount(decoder);
        var dimensions = format == "gif" ? ReadGifCanvas(file).Dimensions
            : CheckedDimensions(decoder.Frames[0].PixelWidth, decoder.Frames[0].PixelHeight);
        long totalPixels = 0;
        for (int index = 0; index < count; index++)
        {
            var frame = decoder.Frames[index];
            CheckedDimensions(frame.PixelWidth, frame.PixelHeight);
            totalPixels += (long)frame.PixelWidth * frame.PixelHeight;
            if (totalPixels > MaximumFramePixels)
                throw new InvalidDataException("The raster frames exceed their total decode budget.");
            if (format == "gif") _ = ReadGifFrame(frame, dimensions);
            // CopyPixels erzwingt die tatsächliche Dekodierung. Ein gültiger
            // Header allein reicht für Bilder aus Dokumenten und Anhängen nicht.
            ValidatePixels(frame);
        }
        return new ImageInfo(format, dimensions.Width, dimensions.Height, count);
    }

    internal static RasterResult Render(string source, int index, bool preview)
    {
        using var file = Program.OpenLocalSnapshot(source);
        string format = Signature(file);
        BitmapDecoder decoder = Decode(file, format);
        int count = FrameCount(decoder);
        if (index > count)
            throw new InvalidDataException("The selected image frame does not exist.");
        BitmapFrame frame = decoder.Frames[index - 1];
        GifCanvas? gif = format == "gif" ? ReadGifCanvas(file) : null;
        Dimensions dimensions = gif?.Dimensions ?? CheckedDimensions(frame.PixelWidth, frame.PixelHeight);
        int orientation = gif == null ? Orientation(frame) : 1;
        int edge = preview ? 1024 : 4000;
        double scale = Math.Min(1, (double)edge / Math.Max(dimensions.Width, dimensions.Height));
        int width = Math.Clamp((int)Math.Round(dimensions.Width * scale), 1, edge);
        int height = Math.Clamp((int)Math.Round(dimensions.Height * scale), 1, edge);
        byte[] sourcePixels;
        Dimensions decoded;
        if (gif != null)
        {
            sourcePixels = CompositeGif(decoder, gif, index);
            decoded = dimensions;
        }
        else
        {
            BitmapSource sourceImage = frame;
            if (scale < 1)
            {
                sourceImage = new TransformedBitmap(frame,
                    new ScaleTransform((double)width / frame.PixelWidth, (double)height / frame.PixelHeight));
            }
            sourcePixels = DecodePixels(sourceImage);
            decoded = CheckedDimensions(sourceImage.PixelWidth, sourceImage.PixelHeight);
        }
        int outputWidth = orientation >= 5 ? height : width;
        int outputHeight = orientation >= 5 ? width : height;
        var pixels = new byte[outputWidth * outputHeight * 4];
        for (int y = 0; y < height; y++)
        {
            int sourceY = (int)((long)y * decoded.Height / height);
            for (int x = 0; x < width; x++)
            {
                int sourceX = (int)((long)x * decoded.Width / width);
                (int targetX, int targetY) = orientation switch
                {
                    2 => (width - 1 - x, y),
                    3 => (width - 1 - x, height - 1 - y),
                    4 => (x, height - 1 - y),
                    5 => (y, x),
                    6 => (height - 1 - y, x),
                    7 => (height - 1 - y, width - 1 - x),
                    8 => (y, width - 1 - x),
                    _ => (x, y)
                };
                int from = (sourceY * decoded.Width + sourceX) * 4;
                int to = (targetY * outputWidth + targetX) * 4;
                int alpha = sourcePixels[from + 3];
                for (int channel = 0; channel < 3; channel++)
                    pixels[to + channel] = (byte)((sourcePixels[from + channel] * alpha + 255 * (255 - alpha) + 127) / 255);
            }
        }

        var image = BitmapSource.Create(outputWidth, outputHeight, 96, 96, PixelFormats.Bgr32, null, pixels, outputWidth * 4);
        WritePng(image);
        return new RasterResult(index, count, outputWidth, outputHeight, scale < 1);
    }

    private static BitmapDecoder Decode(Stream file, string format)
    {
        const BitmapCreateOptions options = BitmapCreateOptions.PreservePixelFormat | BitmapCreateOptions.IgnoreColorProfile;
        const BitmapCacheOption cache = BitmapCacheOption.OnDemand;
        // Für bekannte Formate den integrierten Decoder explizit wählen.
        return format switch
        {
            "png" => new PngBitmapDecoder(file, options, cache),
            "jpg" => new JpegBitmapDecoder(file, options, cache),
            "tiff" => new TiffBitmapDecoder(file, options, cache),
            "gif" => new GifBitmapDecoder(file, options, cache),
            "bmp" => new BmpBitmapDecoder(file, options, cache),
            "heic" or "webp" => BitmapDecoder.Create(file, options, cache),
            _ => throw new InvalidDataException("The image format is unsupported.")
        };
    }

    private static string Signature(FileStream file)
    {
        Span<byte> prefix = stackalloc byte[4096];
        int length = file.ReadAtLeast(prefix, prefix.Length, throwOnEndOfStream: false);
        file.Position = 0;
        ReadOnlySpan<byte> bytes = prefix[..length];
        if (bytes.StartsWith(new byte[] { 137, 80, 78, 71, 13, 10, 26, 10 })) return "png";
        if (bytes.StartsWith(new byte[] { 255, 216, 255 })) return "jpg";
        if (bytes.StartsWith("II*\0"u8) || bytes.StartsWith("MM\0*"u8)) return "tiff";
        if (bytes.StartsWith("GIF87a"u8) || bytes.StartsWith("GIF89a"u8)) return "gif";
        if (bytes.StartsWith("BM"u8)) return "bmp";
        if (length >= 12 && bytes.StartsWith("RIFF"u8) && bytes[8..12].SequenceEqual("WEBP"u8)) return "webp";
        if (length >= 16 && bytes[4..8].SequenceEqual("ftyp"u8))
        {
            int boxEnd = (int)Math.Min(BinaryPrimitives.ReadUInt32BigEndian(bytes), (uint)length);
            for (int offset = 8; offset + 4 <= boxEnd; offset += offset == 8 ? 8 : 4)
            {
                string brand = System.Text.Encoding.ASCII.GetString(bytes.Slice(offset, 4));
                if (brand is "heic" or "heix" or "hevc" or "hevx" or "heim" or "heis" or "hevm" or "hevs")
                    return "heic";
            }
        }
        throw new InvalidDataException("The image format is unsupported.");
    }

    private static int FrameCount(BitmapDecoder decoder)
    {
        int count = decoder.Frames.Count;
        return count is > 0 and <= Program.MaximumPages
            ? count : throw new InvalidDataException("The image must contain between 1 and 1000 frames.");
    }

    private static GifCanvas ReadGifCanvas(FileStream file)
    {
        long position = file.Position;
        try
        {
            file.Position = 6;
            Span<byte> screen = stackalloc byte[7];
            file.ReadExactly(screen);
            var dimensions = CheckedDimensions(BinaryPrimitives.ReadUInt16LittleEndian(screen),
                BinaryPrimitives.ReadUInt16LittleEndian(screen[2..]));
            if ((long)dimensions.Width * dimensions.Height > MaximumGifCanvasPixels)
                throw new InvalidDataException("The GIF canvas exceeds its pixel limit.");
            int backgroundIndex = screen[5];
            int colorCount = 2 << (screen[4] & 7);
            uint background = 0;
            if ((screen[4] & 0x80) != 0 && backgroundIndex < colorCount)
            {
                file.Position += backgroundIndex * 3;
                Span<byte> rgb = stackalloc byte[3];
                file.ReadExactly(rgb);
                // Das Little-Endian-Wort hat im BGRA-Pixelpuffer die Reihenfolge B, G, R, A.
                background = 0xff000000u | ((uint)rgb[0] << 16) | ((uint)rgb[1] << 8) | rgb[2];
            }
            return new GifCanvas(dimensions, background);
        }
        finally { file.Position = position; }
    }

    private static Dimensions CheckedDimensions(int width, int height)
    {
        if (width is <= 0 or > 131_072 || height is <= 0 or > 131_072 || (long)width * height > MaximumPixels)
            throw new InvalidDataException("The image contains a frame that exceeds its pixel limit.");
        return new Dimensions(width, height);
    }

    private static int Orientation(BitmapFrame frame)
    {
        try
        {
            var metadata = frame.Metadata as BitmapMetadata;
            int value = MetadataInteger(metadata, "/app1/ifd/{ushort=274}")
                ?? MetadataInteger(metadata, "/ifd/{ushort=274}") ?? 1;
            return value is >= 1 and <= 8 ? value : 1;
        }
        catch (NotSupportedException) { return 1; }
    }

    private static int? MetadataInteger(BitmapMetadata? metadata, string key) =>
        MetadataValue(metadata, key) switch
        {
            byte number => number,
            ushort number => number,
            _ => null
        };

    private static object? MetadataValue(BitmapMetadata? metadata, string key)
    {
        try { return metadata?.GetQuery(key); }
        catch (NotSupportedException) { return null; }
    }

    private static GifFrame ReadGifFrame(BitmapFrame frame, Dimensions dimensions)
    {
        var metadata = frame.Metadata as BitmapMetadata;
        int left = MetadataInteger(metadata, "/imgdesc/Left") ?? 0;
        int top = MetadataInteger(metadata, "/imgdesc/Top") ?? 0;
        int disposal = MetadataInteger(metadata, "/grctlext/Disposal") ?? 0;
        if (left + frame.PixelWidth > dimensions.Width || top + frame.PixelHeight > dimensions.Height
            || disposal > 3)
            throw new InvalidDataException("The GIF contains an invalid frame rectangle or disposal method.");
        bool transparent = MetadataValue(metadata, "/grctlext/TransparencyFlag") is true;
        return new GifFrame(frame, left, top, disposal, transparent);
    }

    private static byte[] CompositeGif(BitmapDecoder decoder, GifCanvas gif, int index)
    {
        Dimensions dimensions = gif.Dimensions;
        var canvas = new byte[dimensions.Width * dimensions.Height * 4];
        Span<uint> canvasPixels = MemoryMarshal.Cast<byte, uint>(canvas.AsSpan());
        long spent = 0;
        for (int offset = 0; offset < index; offset++)
        {
            GifFrame frame = ReadGifFrame(decoder.Frames[offset], dimensions);
            int width = frame.Image.PixelWidth, height = frame.Image.PixelHeight;
            uint background = frame.Transparent ? 0 : gif.Background;
            if (offset == 0 && background != 0) canvasPixels.Fill(background);
            spent += (long)width * height;
            if (spent > MaximumFramePixels)
                throw new InvalidDataException("The GIF exceeds its frame composition budget.");
            bool keep = offset + 1 == index;
            // Die Anzeige des Zielbildes geschieht vor seiner eigenen Entsorgung.
            // Bei älteren Bildern ist der Effekt von restore-previous ein No-op.
            if (!keep && frame.Disposal is 2 or 3)
            {
                if (frame.Disposal == 2)
                    for (int row = 0; row < height; row++)
                        canvasPixels.Slice((frame.Top + row) * dimensions.Width + frame.Left, width).Fill(background);
                continue;
            }

            byte[] pixels = DecodePixels(frame.Image);
            for (int row = 0; row < height; row++)
            {
                for (int column = 0; column < width; column++)
                {
                    int from = (row * width + column) * 4;
                    if (pixels[from + 3] == 0) continue;
                    int to = ((frame.Top + row) * dimensions.Width + frame.Left + column) * 4;
                    Array.Copy(pixels, from, canvas, to, 4);
                }
            }
        }
        return canvas;
    }

    private static void ValidatePixels(BitmapFrame frame)
    {
        var bitmap = new FormatConvertedBitmap(frame, PixelFormats.Bgra32, null, 0);
        int stride = frame.PixelWidth * 4;
        int rows = Math.Max(1, Math.Min(frame.PixelHeight, (2 * 1024 * 1024) / stride));
        var buffer = new byte[rows * stride];
        for (int y = 0; y < frame.PixelHeight; y += rows)
            bitmap.CopyPixels(new Int32Rect(0, y, frame.PixelWidth, Math.Min(rows, frame.PixelHeight - y)),
                buffer, stride, 0);
    }

    private static byte[] DecodePixels(BitmapSource frame)
    {
        var dimensions = CheckedDimensions(frame.PixelWidth, frame.PixelHeight);
        var bitmap = new FormatConvertedBitmap(frame, PixelFormats.Bgra32, null, 0);
        int stride = dimensions.Width * 4;
        var pixels = new byte[stride * dimensions.Height];
        bitmap.CopyPixels(Int32Rect.Empty, pixels, stride, 0);
        return pixels;
    }

    internal static void WritePng(BitmapSource image)
    {
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(image));
        using var file = new FileStream("raster.png", FileMode.CreateNew);
        encoder.Save(file);
        if (file.Length > MaximumPngBytes)
            throw new InvalidDataException("The rendered PNG exceeds its output limit.");
    }
}
