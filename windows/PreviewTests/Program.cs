using System.Security.Cryptography;
using System.Text;
using PoorMansText;

static void Require(bool condition, string message)
{
    if (!condition)
        throw new InvalidOperationException(message);
}

static void RequireFailure<T>(Action action, string message) where T : Exception
{
    try { action(); }
    catch (T) { return; }
    throw new InvalidOperationException(message);
}

using var temporary = new TemporaryFixture();
string path = Path.Combine(temporary.Path, "complete.md");
int limit = PreviewSections.Limit;
var prefix = "\uFEFF" + new string('a', limit - 5);
const string heading = "🌿 SÜD";
var padding = new string('ä', limit / 2);
var text = prefix + heading + padding + heading;
var bytes = Encoding.UTF8.GetBytes(text);
File.WriteAllBytes(path, bytes);
using (var file = File.OpenRead(path))
{
    var sections = PreviewSections.Read(file, prefix, Convert.ToHexString(SHA256.HashData(bytes)), default);
    Require(sections.Verified && sections.IsLong, "Verified large Markdown document");
    Require(sections.First.End == limit - 2, "Scalar split at first boundary");
    var section = sections.First;
    using var forward = new MemoryStream();
    while (true)
    {
        Require(section.ByteCount <= limit, "Bounded forward excerpt");
        forward.Write(Encoding.UTF8.GetBytes(section.Text));
        if (section.End == sections.Length) break;
        var next = sections.Adjacent(file, section, false, default);
        Require(next.Offset == section.End, "Adjacent forward excerpts");
        section = next;
    }
    var reverse = new List<string>();
    while (true)
    {
        Require(section.ByteCount <= limit, "Bounded backward excerpt");
        reverse.Add(section.Text);
        if (section.Offset == 0) break;
        var previous = sections.Adjacent(file, section, true, default);
        Require(previous.End == section.Offset, "Adjacent backward excerpts");
        section = previous;
    }
    reverse.Reverse();
    Require(forward.ToArray().SequenceEqual(bytes) && Encoding.UTF8.GetBytes(string.Concat(reverse)).SequenceEqual(bytes),
        "All source bytes retained in either direction");

    var first = sections.Find(file, "🌿 süd", 0, false, default)!;
    var last = sections.Find(file, heading, first.End, false, default)!;
    Require(first.Start == limit - 2 && last.End == bytes.Length, "Matches across block boundary");
    var found = first.Excerpt.Selection(first.Start, first.End)!.Value;
    Require(first.Excerpt.Text.Substring(found.Start, found.Length) == heading, "Exact UTF-16 match selection");
    Require(sections.Find(file, heading, last.End, false, default)?.Start == first.Start, "Forward wraparound");
    Require(sections.Find(file, heading, last.Start, true, default)?.Start == first.Start, "Backward boundary match");
    Require(sections.Find(file, heading, first.Start, true, default)?.Start == last.Start, "Backward wraparound");
    Require(sections.Find(file, "absent", 0, false, default) == null, "Missing search term");
    using var canceled = new CancellationTokenSource();
    canceled.Cancel();
    RequireFailure<OperationCanceledException>(() => sections.Find(file, "absent", 0, true, canceled.Token), "Canceled search");

    var verified = sections.Reveal(file, last.Start, last.End, default);
    var marked = verified?.Selection(last.Start, last.End);
    Require(marked.HasValue && verified!.Text.Substring(marked.Value.Start, marked.Value.Length) == heading,
        "Verified late source range");
    Require(sections.Reveal(file, last.Start + 1, last.End, default) == null, "UTF-8 continuation target rejected");
    Require(sections.Reveal(file, 0, last.Start + 1, default) == null, "Invalid remote end of a long target rejected");
    var wide = sections.Reveal(file, first.Start, last.End, default);
    Require(wide?.Selection(first.Start, last.End, partial: true) != null && wide.End < last.End,
        "Beginning of verified long range");
    Require(PreviewSections.Read(file, prefix, null, default).Reveal(file, last.Start, last.End, default) == null,
        "Unverified ranges rejected");
    RequireFailure<PreviewFileChangedException>(() => PreviewSections.Read(file, "wrong", null, default),
        "Renderer prefix must come from the same document");

    string changedPath = Path.Combine(temporary.Path, "changed.md");
    bytes[^1] = (byte)'X';
    File.WriteAllBytes(changedPath, bytes);
    using var changed = File.OpenRead(changedPath);
    Require(!PreviewSections.Read(changed, prefix, Convert.ToHexString(SHA256.HashData(forward.ToArray())), default).Verified,
        "An identical prefix does not verify a modified file");
    RequireFailure<PreviewFileChangedException>(() => sections.Reveal(changed, last.Start, last.End, default),
        "The block hash rejects a different file of the same length");
}

string wrapPath = Path.Combine(temporary.Path, "wrap.md");
File.WriteAllText(wrapPath, prefix + heading + padding, new UTF8Encoding(false));
using (var wrapFile = File.OpenRead(wrapPath))
{
    var sections = PreviewSections.Read(wrapFile, prefix, null, default);
    foreach (bool earlier in new[] { false, true })
        Require(sections.Find(wrapFile, heading, limit, earlier, default)?.Start == limit - 2,
            "Wrap includes matches straddling a search start");
}

if (OperatingSystem.IsWindows())
{
    PreviewFileVersion version;
    using (var file = PreviewFile.Open(path))
    {
        version = PreviewFile.Version(file);
        RequireFailure<IOException>(() => File.OpenWrite(path).Dispose(), "Read lock blocks concurrent writes");
    }
    using (var reopened = PreviewFile.Open(path))
        Require(PreviewFile.Version(reopened) == version, "Stable handle-based file revision");
    File.Move(Path.Combine(temporary.Path, "changed.md"), path, overwrite: true);
    using var replaced = PreviewFile.Open(path);
    Require(PreviewFile.Version(replaced) != version, "Same-size file replacement changes its identity");
}

Console.WriteLine("Markdown preview fixture checks passed.");

internal sealed class TemporaryFixture : IDisposable
{
    internal string Path { get; } = Directory.CreateTempSubdirectory("pmt-preview-test-").FullName;
    public void Dispose() => Directory.Delete(Path, recursive: true);
}
