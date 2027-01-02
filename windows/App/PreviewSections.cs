using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace PoorMansText;

internal sealed record PreviewExcerpt(long Offset, int ByteCount, string Text)
{
    internal long End => Offset + ByteCount;

    internal (int Start, int Length)? Selection(long start, long end, bool partial = false)
    {
        if (start < Offset || end < start || start > End || (start == End && end > start) || (!partial && end > End))
            return null;
        var bytes = Encoding.UTF8.GetBytes(Text);
        try
        {
            int before = PreviewSections.Utf8.GetCharCount(bytes.AsSpan(0, (int)(start - Offset)));
            int count = PreviewSections.Utf8.GetCharCount(bytes.AsSpan((int)(start - Offset), (int)(Math.Min(end, End) - start)));
            return (before, count);
        }
        catch (DecoderFallbackException) { return null; }
    }
}

internal sealed record PreviewHit(PreviewExcerpt Excerpt, long Start, long End);
internal sealed class PreviewFileChangedException : IOException { }

internal sealed class PreviewSections
{
    internal const int Limit = 256 * 1024;
    internal static readonly UTF8Encoding Utf8 = new(false, true);
    private readonly byte[][]? verifiedHashes;
    internal PreviewExcerpt First { get; }
    internal long Length { get; }
    internal bool IsLong => First.End < Length;
    internal bool Verified => verifiedHashes != null;

    private PreviewSections(PreviewExcerpt first, long length, byte[][]? hashes)
    {
        First = first;
        Length = length;
        verifiedHashes = hashes;
    }

    internal static PreviewSections Read(Stream stream, string renderedPrefix, string? expectedHash, CancellationToken token)
    {
        long length = stream.Length;
        if (length > 1_073_741_824)
            throw new InvalidDataException("Markdown exceeds the preview limit.");
        var first = Forward(0, length, length, (offset, count) => Bytes(stream, offset, count, token));
        if (!string.Equals(first.Text, renderedPrefix, StringComparison.Ordinal))
            throw new PreviewFileChangedException();
        if (expectedHash == null)
            return new(first, length, null);
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        var hashes = new List<byte[]>();
        for (long offset = 0; offset < length; offset += Limit)
        {
            var bytes = Bytes(stream, offset, (int)Math.Min(Limit, length - offset), token);
            hash.AppendData(bytes);
            hashes.Add(SHA256.HashData(bytes));
        }
        bool matches = string.Equals(Convert.ToHexString(hash.GetHashAndReset()), expectedHash, StringComparison.OrdinalIgnoreCase);
        return new(first, length, matches ? [.. hashes] : null);
    }

    internal PreviewExcerpt Adjacent(Stream stream, PreviewExcerpt current, bool earlier, CancellationToken token)
    {
        if (!earlier)
            return Forward(current.End, Length, Length, (offset, count) => Bytes(stream, offset, count, token));
        if (current.Offset == First.End)
            return First;
        return Backward(stream, current.Offset > First.End ? First.End : 0, current.Offset, token);
    }

    internal PreviewExcerpt? Reveal(Stream stream, long start, long end, CancellationToken token)
    {
        if (!Verified || start < 0 || end < start || end > Length)
            return null;
        if (First.Selection(start, end) != null)
            return First;
        var section = Forward(ExcerptStart(start, end), Length, Length,
            (offset, count) => VerifiedBytes(stream, offset, count, token));
        if (end > section.End && end < Length && Continues(VerifiedBytes(stream, end, 1, token)[0]))
            return null;
        return section.Selection(start, end, partial: true) == null ? null : section;
    }

    internal PreviewHit? Find(Stream stream, string query, long start, bool earlier, CancellationToken token)
    {
        if (query.Length == 0)
            return null;
        if (query.Length > 512)
            throw new ArgumentOutOfRangeException(nameof(query));
        // Ein Textfeld kann kurzzeitig ein einzelnes Surrogat enthalten.
        try { _ = Utf8.GetByteCount(query); }
        catch (EncoderFallbackException) { return null; }
        int overlap = query.Length * 4 + 8;
        start = Math.Clamp(start, 0, Length);
        (long Low, long High)[] spans = earlier
            ? [(0, start), (Math.Max(0, start - overlap), Length)]
            : [(start, Length), (0, Math.Min(Length, start + overlap))];
        for (int pass = 0; pass < spans.Length; pass++)
        {
            var (low, high) = spans[pass];
            long cursor = earlier ? high : low;
            while (earlier ? cursor > low : cursor < high)
            {
                token.ThrowIfCancellationRequested();
                var section = earlier ? Backward(stream, low, cursor, token)
                    : Forward(cursor, high, Length, (offset, count) => Bytes(stream, offset, count, token));
                int position = earlier ? section.Text.LastIndexOf(query, StringComparison.OrdinalIgnoreCase)
                    : section.Text.IndexOf(query, StringComparison.OrdinalIgnoreCase);
                if (position >= 0)
                {
                    long first = section.Offset + Utf8.GetByteCount(section.Text.AsSpan(0, position));
                    long end = first + Utf8.GetByteCount(section.Text.AsSpan(position, query.Length));
                    if (pass == 1 && (earlier ? end <= start : first >= start))
                        break;
                    var visible = First.Selection(first, end) != null ? First
                        : Forward(ExcerptStart(first, end), Length, Length,
                            (offset, count) => Bytes(stream, offset, count, token));
                    return new(visible, first, end);
                }
                if (earlier)
                {
                    if (section.Offset == low || section.Offset + overlap >= cursor) break;
                    cursor = section.Offset + overlap;
                }
                else
                {
                    if (section.End == high || section.End - overlap <= cursor) break;
                    cursor = section.End - overlap;
                }
            }
        }
        return null;
    }

    private static long ExcerptStart(long start, long end) =>
        Math.Max(0, start - Math.Min(Limit / 4, Math.Max(0, Limit - (end - start))));

    private byte[] VerifiedBytes(Stream stream, long offset, int count, CancellationToken token)
    {
        var result = new byte[count];
        if (count == 0)
            return result;
        long end = offset + count;
        int first = (int)(offset / Limit), last = (int)((end - 1) / Limit);
        for (int index = first; index <= last; index++)
        {
            long blockStart = (long)index * Limit;
            var bytes = Bytes(stream, blockStart, (int)Math.Min(Limit, Length - blockStart), token);
            if (!SHA256.HashData(bytes).AsSpan().SequenceEqual(verifiedHashes![index]))
                throw new PreviewFileChangedException();
            long lower = Math.Max(offset, blockStart), upper = Math.Min(end, blockStart + bytes.Length);
            bytes.AsSpan((int)(lower - blockStart), (int)(upper - lower)).CopyTo(result.AsSpan((int)(lower - offset)));
        }
        return result;
    }

    private static PreviewExcerpt Forward(long start, long end, long fileEnd, Func<long, int, byte[]> read)
    {
        int length = (int)Math.Min(Limit, end - start);
        // Das Ende eines Suchabschnitts kann vor dem tatsächlichen
        // Dateiende mitten in einem UTF-8-Zeichen liegen.
        var bytes = read(start, length + (start + length < fileEnd ? 1 : 0));
        int lower = 0, upper = length;
        while (lower < upper && start > 0 && Continues(bytes[lower]) && lower < 3) lower++;
        if (upper < bytes.Length)
            while (upper > lower && Continues(bytes[upper]) && length - upper < 3) upper--;
        return new(start + lower, upper - lower, Utf8.GetString(bytes.AsSpan(lower, upper - lower)));
    }

    private PreviewExcerpt Backward(Stream stream, long start, long end, CancellationToken token)
    {
        long offset = Math.Max(start, end - Limit);
        int length = (int)(end - offset);
        var bytes = Bytes(stream, offset, length + (end < Length ? 1 : 0), token);
        int lower = 0, upper = length;
        while (lower < upper && offset > 0 && Continues(bytes[lower]) && lower < 3) lower++;
        if (upper < bytes.Length)
            while (upper > lower && Continues(bytes[upper]) && length - upper < 3) upper--;
        return new(offset + lower, upper - lower, Utf8.GetString(bytes.AsSpan(lower, upper - lower)));
    }

    private static bool Continues(byte value) => (value & 0xC0) == 0x80;

    private static byte[] Bytes(Stream stream, long offset, int count, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        stream.Position = offset;
        var bytes = new byte[count];
        stream.ReadExactly(bytes);
        token.ThrowIfCancellationRequested();
        return bytes;
    }
}
