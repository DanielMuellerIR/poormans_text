using System.Buffers.Binary;
using System.IO;
using System.Text;

namespace PoorMansText;

internal static class ClipboardRtfd
{
    internal sealed record Entry(string Name, ReadOnlyMemory<byte> Bytes);
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);
    private const int MaximumEntries = 1024;

    internal static Entry[] Parse(byte[] container)
    {
        if (container.Length < 16 || !container.AsSpan(0, 4).SequenceEqual("rtfd"u8))
            throw Invalid();
        var reader = new Reader(container.AsMemory(4));

        // Flat RTFD v0 trägt ein Verzeichnis, dann die Namen, die einzelnen
        // Blockgrößen und schließlich die gleich geordneten Datei-Blöcke.
        if (reader.Number() != 0 || reader.Number() != 3)
            throw Invalid();
        int count = reader.Length();
        if (count < 1 || count > MaximumEntries)
            throw Invalid();
        var names = new string[count];
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        bool hasText = false;
        for (int i = 0; i < count; i++)
        {
            int length = reader.Length();
            if (length is < 1 or > 1024)
                throw Invalid();
            string name;
            try { name = StrictUtf8.GetString(reader.Take(length).Span); }
            catch (DecoderFallbackException) { throw Invalid(); }
            if (name != "." && !IsPlainFilename(name))
                throw Invalid();
            if (!seen.Add(name.Normalize(NormalizationForm.FormC)))
                throw Invalid();
            if (name.Equals("TXT.rtf", StringComparison.OrdinalIgnoreCase))
            {
                name = "TXT.rtf";
                hasText = true;
            }
            names[i] = name;
        }
        if (!hasText)
            throw Invalid();

        var lengths = new int[count];
        for (int i = 0; i < count; i++)
            lengths[i] = reader.Length();

        var entries = new List<Entry>(count);
        for (int i = 0; i < count; i++)
        {
            var block = new Reader(reader.Take(lengths[i]));
            // Verweise, Unterverzeichnisse und andere Wrapper-Typen werden
            // abgewiesen. Der Eintrag "." enthält nur Dateimetadaten.
            if (block.Number() != 1)
                throw Invalid();
            uint indicator = block.Number();
            int size;
            if (indicator == 0x80000000)
            {
                size = block.Length();
                _ = block.Take(block.Length());
            }
            else
                size = Reader.ToLength(indicator);
            var contents = block.Take(size);
            if (!block.Empty)
                throw Invalid();
            if (names[i] == ".")
                continue;
            if (names[i] == "TXT.rtf" && !contents.Span.StartsWith(@"{\rtf"u8))
                throw Invalid();
            entries.Add(new Entry(names[i], contents));
        }
        if (reader.TrailingBytes.IndexOfAnyExcept((byte)0) >= 0)
            throw Invalid();
        return entries.ToArray();
    }

    private static bool IsPlainFilename(string name)
    {
        if (name.Length > 255 || name == ".." || name.EndsWith(' ') || name.EndsWith('.')
            || name.IndexOfAny(['\\', '/', ':', '*', '?', '"', '<', '>', '|']) >= 0
            || name.Any(character => character < 32))
            return false;
        string stem = name.Split('.', 2)[0].TrimEnd(' ').ToUpperInvariant();
        if (stem is "CON" or "PRN" or "AUX" or "NUL" or "CONIN$" or "CONOUT$")
            return false;
        return stem.Length != 4 || !(stem.StartsWith("COM", StringComparison.Ordinal)
            || stem.StartsWith("LPT", StringComparison.Ordinal)) || !"123456789¹²³".Contains(stem[3]);
    }

    private static ClipboardReadException Invalid() => new(ClipboardProblem.FlatRtfd);

    private ref struct Reader(ReadOnlyMemory<byte> buffer)
    {
        private int offset;
        internal bool Empty => offset == buffer.Length;
        internal ReadOnlySpan<byte> TrailingBytes => buffer.Span[offset..];
        internal uint Number() => BinaryPrimitives.ReadUInt32LittleEndian(Take(sizeof(uint)).Span);
        internal int Length() => ToLength(Number());

        internal static int ToLength(uint number)
        {
            if (number > ClipboardSnapshot.MaximumBytes)
                throw Invalid();
            return (int)number;
        }

        internal ReadOnlyMemory<byte> Take(int length)
        {
            if (length > buffer.Length - offset)
                throw Invalid();
            var value = buffer.Slice(offset, length);
            offset += length;
            return value;
        }
    }
}
