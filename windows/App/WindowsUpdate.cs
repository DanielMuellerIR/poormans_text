using System.IO;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text.Json;

namespace PoorMansText;

internal sealed record UpdatePackage(long Size, string Sha256);
internal sealed record WindowsUpdate(string Version, string Architecture, UpdatePackage Package)
{
    internal const string PublicKey = "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEBs0r8iyPI3PB10WkNgf75ckK2rgWztu5fokf4hemyDJ6AKTzgCyds4bdnfWsXltUOYfPUcAM3U5qm1v94Gsm4w==";
    // DisplayVersion in der Registry kann von Dritten geändert worden sein.
    internal static string? InstalledVersion(Func<string, string?> registration, string? processPath) =>
        registration("InstallLocation") is { } directory &&
        Path.Combine(directory, "PoorMansText.exe").Equals(processPath, StringComparison.OrdinalIgnoreCase)
            ? typeof(WindowsUpdate).Assembly.GetName().Version!.ToString(3) : null;

    private const string Releases = "https://github.com/DanielMuellerIR/poormans_text/releases/";
    private sealed record Envelope(byte[] Payload, byte[] Signature);
    private sealed record Manifest(string Schema, string Version, UpdatePackage X64, UpdatePackage Arm64);
    private static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };
    private static readonly HttpClient Client = new(new HttpClientHandler
    {
        AllowAutoRedirect = false, UseCookies = false
    }) { Timeout = Timeout.InfiniteTimeSpan };

    private static System.Version ParseVersion(string value) =>
        System.Version.TryParse(value, out var version) && version.Build >= 0 && version.Revision == -1
            && version.ToString() == value ? version : throw new InvalidDataException();

    internal static WindowsUpdate? Verify(byte[] data, string installed, string architecture, string publicKey)
    {
        // Nur die unveränderten, signierten Bytes auswerten. Keine URLs, Pfade
        // oder Kommandozeilen aus der heruntergeladenen Datei übernehmen.
        var envelope = JsonSerializer.Deserialize<Envelope>(data, Json) ?? throw new InvalidDataException();
        using var key = ECDsa.Create();
        key.ImportSubjectPublicKeyInfo(Convert.FromBase64String(publicKey), out _);
        if (envelope.Payload == null || envelope.Signature is not { Length: 64 } ||
            !key.VerifyData(envelope.Payload, envelope.Signature, HashAlgorithmName.SHA256,
                DSASignatureFormat.IeeeP1363FixedFieldConcatenation))
            throw new InvalidDataException();
        var manifest = JsonSerializer.Deserialize<Manifest>(envelope.Payload, Json) ?? throw new InvalidDataException();
        if (manifest.Schema != "org.poormans-text.windows.1")
            throw new InvalidDataException();
        var package = architecture switch
        {
            "x64" => manifest.X64, "arm64" => manifest.Arm64, _ => throw new InvalidDataException()
        };
        if (package is not { Size: > 0 and <= 1073741824, Sha256.Length: 64 } || !package.Sha256.All(char.IsAsciiHexDigit))
            throw new InvalidDataException();
        return ParseVersion(manifest.Version) > ParseVersion(installed)
            ? new(manifest.Version, architecture, package) : null;
    }

    internal static bool Allowed(Uri uri) => uri.IsAbsoluteUri && uri.Scheme == "https" && uri.IsDefaultPort &&
        uri.UserInfo.Length == 0 && uri.Host is "github.com" or "release-assets.githubusercontent.com" or "objects.githubusercontent.com";

    private static async Task FetchAsync(Uri url, Stream target, long limit, CancellationToken token, IProgress<int>? progress = null)
    {
        for (int hop = 0; hop <= 5 && Allowed(url); hop++)
        {
            using var response = await Client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, token).ConfigureAwait(false);
            if ((int)response.StatusCode is 301 or 302 or 303 or 307 or 308 && response.Headers.Location is { } location)
            {
                url = new Uri(url, location);
                continue;
            }
            if (response.StatusCode != HttpStatusCode.OK || response.Content.Headers.ContentLength > limit)
                throw new HttpRequestException();
            using var source = await response.Content.ReadAsStreamAsync(token).ConfigureAwait(false);
            var buffer = new byte[81920];
            long total = 0;
            int last = -1;
            while (await source.ReadAsync(buffer, token).ConfigureAwait(false) is int count && count != 0)
            {
                total += count;
                if (total > limit)
                    throw new InvalidDataException();
                await target.WriteAsync(buffer.AsMemory(0, count), token).ConfigureAwait(false);
                int percent = (int)(100 * total / limit);
                if (percent != last)
                    progress?.Report(last = percent);
            }
            return;
        }
        throw new InvalidDataException();
    }

    internal static async Task<WindowsUpdate?> CheckAsync(string installed, string architecture, CancellationToken token)
    {
        using var bytes = new MemoryStream();
        await FetchAsync(new Uri(Releases + "latest/download/windows-update.json"), bytes, 65536, token);
        return Verify(bytes.ToArray(), installed, architecture, PublicKey);
    }

    internal async Task DownloadAsync(Stream output, IProgress<int> progress, CancellationToken token)
    {
        var url = new Uri($"{Releases}download/v{Version}/Poor-Mans-Text-{Version}-windows-{Architecture}-Setup.exe");
        await FetchAsync(url, output, Package.Size, token, progress);
    }

    internal async Task VerifyFileAsync(Stream input, CancellationToken token)
    {
        if (input.Length != Package.Size ||
            !CryptographicOperations.FixedTimeEquals(await SHA256.HashDataAsync(input, token), Convert.FromHexString(Package.Sha256)))
            throw new InvalidDataException();
    }
}
