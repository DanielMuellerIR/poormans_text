using System.Buffers.Binary;
using System.IO;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Windows.Media.Imaging;

namespace PoorMansText;

internal sealed record PreviewAsset(string Url, string Path, string Hash, long ByteCount);
internal sealed record PreviewAnchor(string Id, int Offset, int Length);
internal sealed record PreviewContent(
    string Text, string Html, bool Limited, bool MatchesOutput, PreviewAnchor[] Anchors, PreviewAsset[] Assets);
internal sealed record PreviewRaster(byte[] Png, int Count, JsonElement Diagnostics);

internal static partial class PreviewData
{
    private const int MaximumPngBytes = 20 * 1024 * 1024;
    private static readonly byte[] PngHeader = [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82];

    [GeneratedRegex(@"\Ahttps://pmt\.invalid/[A-Za-z0-9_-]+/[0-9]+\z", RegexOptions.CultureInvariant)]
    private static partial Regex AssetUrl();

    internal static async Task<PreviewContent> LoadAsync(
        CliBridge cli, ConversionItem result, string markdown, string language, string? expectedHash,
        CancellationToken cancellationToken)
    {
        if (result.OutputDirectory is not { } outputDirectory)
            throw new InvalidDataException();
        // Für ein Sammlungsdokument bleiben die Assets seiner eigenen Ausgabe registriert.
        var document = result.Json.Array("documents").FirstOrDefault(item =>
            string.Equals(item.String("markdownFile"), markdown, StringComparison.OrdinalIgnoreCase));
        var paths = (document.ValueKind == JsonValueKind.Object ? document : result.Json)
            .Array("assets").Select(asset => asset.AsString()).OfType<string>()
            .Where(Path.IsPathFullyQualified).Distinct(StringComparer.OrdinalIgnoreCase).Take(1024).ToArray();
        var registered = paths.Select(WindowsPath).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var response = await RunRequestAsync(cli, "render-preview", new
        {
            markdownFile = markdown, outputDirectory, assets = paths, language, expectedHash,
        }, cancellationToken).ConfigureAwait(false);
        var data = response.Data;
        if (!response.Ok || data.String("html") is not { } html || data.String("text") is not { } text
            || html.Length > 1_500_000 || text.Length > 256 * 1024)
            throw new InvalidDataException(response.Error);
        var assets = data.Array("images").Take(64).Select(asset => new PreviewAsset(
            asset.String("url") ?? "", asset.String("path") ?? "", asset.String("sha256") ?? "", Long(asset, "byteCount")))
            .Where(asset => AssetUrl().IsMatch(asset.Url) && registered.Contains(WindowsPath(asset.Path))
                && Path.IsPathFullyQualified(asset.Path) && asset.Hash.Length == 64 && asset.ByteCount > 0)
            .GroupBy(asset => asset.Url, StringComparer.Ordinal).Where(group => group.Count() == 1)
            .Select(group => group.Single()).ToArray();
        var anchors = data.Array("anchors").Take(50_000).Select(anchor => new PreviewAnchor(
            anchor.String("id") ?? "", anchor.Number("utf8Offset"), anchor.Number("utf8Length")))
            .Where(anchor => anchor.Id.Length is > 0 and <= 128 && anchor.Offset is >= 0 and < 262_144
                && anchor.Length > 0 && anchor.Length <= 262_144 - anchor.Offset).ToArray();
        cancellationToken.ThrowIfCancellationRequested();
        return new PreviewContent(text, html, data.IsTrue("limited"), data.IsTrue("matchesExpectedOutput"),
            anchors, assets);
    }

    internal static Task<CliResponse> VerifySourceAsync(
        CliBridge cli, string input, JsonElement expected, CancellationToken cancellationToken) =>
        RunRequestAsync(cli, "verify-source", new { input, expected }, cancellationToken);

    internal static async Task<PreviewRaster?> RasterAsync(
        CliBridge cli, string path, string kind, int index, string hash, long byteCount,
        CancellationToken cancellationToken)
    {
        var response = await cli.RunAsync(
            ["--json", "--preview-" + kind, index.ToString(System.Globalization.CultureInfo.InvariantCulture), "--", path],
            cancellationToken).ConfigureAwait(false);
        cancellationToken.ThrowIfCancellationRequested();
        return response.Ok ? ValidateRaster(response.Data.Field("preview"), kind, index, hash, byteCount) : null;
    }

    internal static PreviewRaster? ValidateRaster(JsonElement data, string kind, int index, string hash,
        long byteCount, int maximumBytes = MaximumPngBytes)
    {
        var identity = data.Field("sourceIdentity");
        var encoded = data.String("png");
        int width = data.Number("width"), height = data.Number("height"), count = data.Number("count");
        if (data.String("kind") != kind || data.Number("index") != index || count < index
            || width is < 1 or > 2048 || height is < 1 or > 2048 || !MatchesIdentity(identity, hash, byteCount)
            || encoded == null || encoded.Length > (maximumBytes + 2) / 3 * 4)
            return null;

        var png = Convert.FromBase64String(encoded);
        if (png.Length < 33 || png.Length > maximumBytes || png.Length != data.Number("byteCount")
            || !png.AsSpan().StartsWith(PngHeader)
            || BinaryPrimitives.ReadInt32BigEndian(png.AsSpan(16, 4)) != width
            || BinaryPrimitives.ReadInt32BigEndian(png.AsSpan(20, 4)) != height
            || !string.Equals(Convert.ToHexString(SHA256.HashData(png)), data.String("sha256"), StringComparison.OrdinalIgnoreCase))
            return null;
        return new PreviewRaster(png, count, data.Field("diagnostics"));
    }

    internal static BitmapSource Decode(PreviewRaster raster)
    {
        using var stream = new MemoryStream(raster.Png, writable: false);
        var frame = BitmapFrame.Create(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
        if (frame.PixelWidth != BinaryPrimitives.ReadInt32BigEndian(raster.Png.AsSpan(16, 4))
            || frame.PixelHeight != BinaryPrimitives.ReadInt32BigEndian(raster.Png.AsSpan(20, 4)))
            throw new InvalidDataException("Invalid raster dimensions.");
        frame.Freeze();
        return frame;
    }

    private static string WindowsPath(string path) => path.Replace('/', '\\');

    private static bool MatchesIdentity(JsonElement identity, string hash, long byteCount) =>
        Long(identity, "byteCount") == byteCount
        && string.Equals(identity.String("sha256"), hash, StringComparison.OrdinalIgnoreCase);

    internal static long Long(JsonElement element, string name) =>
        element.Field(name) is { ValueKind: JsonValueKind.Number } number && number.TryGetInt64(out long value)
            ? value : -1;

    private static async Task<CliResponse> RunRequestAsync(
        CliBridge cli, string operation, object request, CancellationToken cancellationToken)
    {
        var directory = Directory.CreateTempSubdirectory("pmt-preview-");
        try
        {
            var path = Path.Combine(directory.FullName, "request.json");
            await File.WriteAllBytesAsync(path, JsonSerializer.SerializeToUtf8Bytes(request), cancellationToken)
                .ConfigureAwait(false);
            return await cli.RunAsync(["--json", operation, "--request", path], cancellationToken)
                .ConfigureAwait(false);
        }
        finally
        {
            directory.Delete(recursive: true);
        }
    }
}
