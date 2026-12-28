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

if (args is ["--interrupt", var directory])
{
    using var download = new UpdateDownload(directory);
    using var output = download.CreateFile();
    output.Write("partial"u8);
    output.Flush(true);
    Environment.Exit(0); // beendet ohne Dispose der beiden Handles
}

if (args is ["--interrupt-before-receipt", var earlyDirectory])
{
    using var download = new UpdateDownload(earlyDirectory);
    using var output = download.CreateFile(() => Environment.Exit(0));
    throw new Exception("Der Prozess wurde vor der Quittung nicht beendet.");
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
var running = typeof(WindowsUpdate).Assembly.GetName().Version!.ToString(3);
foreach (var foreign in new[] { "0.0.1", "99.99.99" })
{
    string? Registration(string name) => name == "InstallLocation" ? "Install" : foreign;
    var current = WindowsUpdate.InstalledVersion(Registration, Path.Combine("Install", "PoorMansText.exe"));
    Require(current == running);
    Require(WindowsUpdate.Verify(Signed(running), current!, "x64", pinned) == null);
    Require(WindowsUpdate.Verify(Signed("2.0.0"), current!, "x64", pinned) != null);
    Require(WindowsUpdate.InstalledVersion(Registration, "Portable.exe") == null);
}
if (OperatingSystem.IsWindows())
{
    var folder = Directory.CreateTempSubdirectory("pmt-update-test-");
    try
    {
        var foreign = Path.Combine(folder.FullName, $"setup-{Guid.NewGuid():N}.exe");
        File.WriteAllText(foreign, "foreign");
        using var active = new UpdateDownload(folder.FullName);
        using (var stream = active.CreateFile()) stream.Write("active"u8);
        using var earlyChild = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(Environment.ProcessPath!)
        {
            UseShellExecute = false, ArgumentList = { "--interrupt-before-receipt", folder.FullName }
        })!;
        Require(earlyChild.WaitForExit(15000) && earlyChild.ExitCode == 0);
        Require(folder.GetFiles("*.exe").Length == 2 && folder.GetFiles("*.pending").Length == 2);
        using var child = System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(Environment.ProcessPath!)
        {
            UseShellExecute = false, ArgumentList = { "--interrupt", folder.FullName }
        })!;
        Require(child.WaitForExit(15000) && child.ExitCode == 0);
        Require(folder.GetFiles("*.exe").Length == 3);
        UpdateDownload.CleanAbandoned(folder.FullName);
        Require(folder.GetFiles("*.exe").Length == 2 && folder.GetFiles("*.pending").Length == 1);
        Require(File.ReadAllText(active.FileName) == "active" && File.ReadAllText(foreign) == "foreign");
        using (var verified = active.OpenVerifiedIdentity()) Require(verified.Length == 6);
        var replaced = new UpdateDownload(folder.FullName);
        using (var stream = replaced.CreateFile()) stream.Write("same"u8);
        File.Move(replaced.FileName, replaced.FileName + ".old");
        File.WriteAllText(replaced.FileName, "same");
        try { using var wrong = replaced.OpenVerifiedIdentity(); throw new Exception("Fremde Datei akzeptiert."); }
        catch (IOException) { }
        replaced.Dispose();
        Require(folder.GetFiles("*.pending").Length == 1);
        Require(File.ReadAllText(replaced.FileName) == "same");
    }
    finally { folder.Delete(true); }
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
