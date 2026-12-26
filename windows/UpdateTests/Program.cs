using PoorMansText;
using System.Security.Cryptography;
using System.Text.Json;

static void Require(bool valid)
{
    if (!valid) throw new Exception("Unerwartetes Prüfergebnis.");
}

static async Task Reject(Func<Task> action)
{
    try { await action(); }
    catch (InvalidDataException) { return; }
    throw new Exception("Ungültiges Update akzeptiert.");
}

using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
string pinned = Convert.ToBase64String(key.ExportSubjectPublicKeyInfo());
byte[] fixture = "Setup-Test"u8.ToArray();
var x64 = new { size = fixture.Length, sha256 = Convert.ToHexString(SHA256.HashData(fixture)) };
var arm64 = new { size = 23, sha256 = new string('b', 64) };
byte[] Signed(string version, bool tamper = false)
{
    var payload = JsonSerializer.SerializeToUtf8Bytes(new { schema = "org.poormans-text.windows.1", version, x64, arm64 });
    var signature = key.SignData(payload, HashAlgorithmName.SHA256);
    if (tamper) payload[10] ^= 1;
    return JsonSerializer.SerializeToUtf8Bytes(new { payload, signature });
}
var data = Signed("1.2.10");
WindowsUpdate? Check(byte[] bytes, string arch = "x64") => WindowsUpdate.Verify(bytes, "1.2.9", arch, pinned);
var offer = Check(data)!;
Require(offer.Version == "1.2.10" && Check(data, "arm64")!.Package.Size == 23);
Require(Check(Signed("1.2.9")) == null && Check(Signed("1.2.8")) == null);
foreach (var bad in new[] { Signed("1.2.10", true), Signed("1.2.10/.."), Signed("1.2.010"), Signed("1.2.10.1") })
    await Reject(() => Task.FromResult(Check(bad)));
await Reject(() => Task.FromResult(Check(data, "x86")));
await Reject(() => Task.FromResult(WindowsUpdate.Verify(data, "1.2.9", "x64", WindowsUpdate.PublicKey)));
await offer.VerifyFileAsync(new MemoryStream(fixture), default);
fixture[0] ^= 1;
await Reject(() => offer.VerifyFileAsync(new MemoryStream(fixture), default));
await Reject(() => offer.VerifyFileAsync(new MemoryStream(), default));
foreach (string url in new[] { "https://github.com.evil.example", "https://github.com:88", "http://github.com", "https://x@github.com" })
    Require(!WindowsUpdate.Allowed(new Uri(url)));
Require(WindowsUpdate.Allowed(new Uri("https://release-assets.githubusercontent.com/file")));
Console.WriteLine("Signatur, Zielplattform, Versionsfolge, Download und Umleitungen geprüft.");

if (args.Length == 2)
{
    var envelope = File.ReadAllBytes(Path.Combine(args[0], "windows-update.json"));
    foreach (var arch in new[] { "x64", "arm64" })
    {
        var update = WindowsUpdate.Verify(envelope, "0.0.0", arch, WindowsUpdate.PublicKey)!;
        Require(update.Version == args[1]);
        using var file = File.OpenRead(Path.Combine(args[0], $"Poor-Mans-Text-{args[1]}-windows-{arch}-Setup.exe"));
        await update.VerifyFileAsync(file, default);
        Console.WriteLine($"{arch} {update.Version} OK");
    }
}
