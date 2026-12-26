using System.Text;

internal sealed unsafe partial class Pdf
{
    private readonly record struct AnnotationGlyph(Rune Text, Box? Bounds);

    // Diese Zusatzarbeit bleibt auch bei tausenden deckungsgleichen Links
    // begrenzt. Ohne gesicherten Textbezug bleibt das Ziel im Anhang.
    private int remainingExcerptBytes = 8 * 1024 * 1024;
    private int remainingRegions = 16_384;
    private int remainingGlyphChecks = 32_000_000;

    private List<string>? SelectedLines(IntPtr annotation, Box rectangle,
        List<AnnotationGlyph> glyphs, ref int pageBytes)
    {
        if (glyphs.Count == 0 || pageBytes == 0 || remainingExcerptBytes == 0) return null;
        bool hasQuads = HasAnnotationKey(annotation, "QuadPoints");
        nuint count = hasQuads ? PdfNative.FPDFAnnot_CountAttachmentPoints(annotation) : 1;
        if (count is 0 or > 1024 || count > (nuint)remainingRegions
            || count > (nuint)(remainingGlyphChecks / glyphs.Count)) return null;
        remainingRegions -= (int)count;
        remainingGlyphChecks -= (int)count * glyphs.Count;
        int limit = Math.Min(65_536, Math.Min(pageBytes, remainingExcerptBytes));
        var lines = new List<string>();
        int used = 0;
        for (nuint i = 0; i < count; i++)
        {
            Box region = rectangle;
            if (hasQuads)
            {
                if (PdfNative.FPDFAnnot_GetAttachmentPoints(annotation, i, out var quad) == 0
                    || RectangleOf(quad) is not { } box || !Contains(rectangle, box)) return null;
                region = box;
            }
            int previous = lines.Count;
            var text = new StringBuilder();
            bool gap = false;
            for (int j = 0; j < glyphs.Count; j++)
            {
                var glyph = glyphs[j];
                if (glyph.Text.Value is 10 or 11 or 12 or 13 or 0x85 or 0x2028 or 0x2029)
                {
                    if (!FinishLine()) return null;
                    continue;
                }
                if (glyph.Bounds == null)
                {
                    if (text.Length != 0 && !gap) text.Append(glyph.Text.ToString());
                    continue;
                }
                if (!Contains(region, glyph.Bounds))
                {
                    if (text.Length != 0) gap = true;
                    // Keine Teilwörter verlinken, wenn das Rechteck ein
                    // Zeichen am Rand des Wortes abschneidet.
                    if (j > 0 && JoinsWord(glyphs[j - 1]) && JoinsWord(glyph)
                        && Contains(region, glyphs[j - 1].Bounds!)) return null;
                    continue;
                }
                if (gap || (j > 0 && text.Length == 0 && JoinsWord(glyphs[j - 1]) && JoinsWord(glyph)))
                    return null;
                text.Append(glyph.Text.ToString());
            }
            if (!FinishLine() || lines.Count == previous) return null;

            bool FinishLine()
            {
                gap = false;
                if (text.Length == 0) return true;
                string line = text.ToString().Trim();
                text.Clear();
                used += Encoding.UTF8.GetByteCount(line);
                if (line.Length == 0 || used > limit || lines.Count >= 1024) return false;
                lines.Add(line);
                return true;
            }
        }
        remainingExcerptBytes -= used;
        pageBytes -= used;
        return lines;
    }

    private static bool JoinsWord(AnnotationGlyph glyph) =>
        glyph.Bounds != null && (Rune.IsLetterOrDigit(glyph.Text) || glyph.Text.Value == '_');

    private static bool Contains(Box outer, Box inner) =>
        outer.X - 1 <= inner.X && outer.Y - 1 <= inner.Y
        && outer.Right + 1 >= inner.Right && outer.Top + 1 >= inner.Top;

    private static Box? RectangleOf(PdfNative.Quad q)
    {
        // Ein schräges oder unvollständiges Viereck darf nicht durch das
        // umschließende Rechteck zusätzliche Wörter in den Link aufnehmen.
        var points = new[] { (q.X1, q.Y1), (q.X2, q.Y2), (q.X3, q.Y3), (q.X4, q.Y4) };
        if (points.Any(p => !float.IsFinite(p.Item1) || !float.IsFinite(p.Item2))) return null;
        var xs = points.Select(p => p.Item1).Distinct().Order().ToArray();
        var ys = points.Select(p => p.Item2).Distinct().Order().ToArray();
        if (xs.Length != 2 || ys.Length != 2 || points.Distinct().Count() != 4) return null;
        return new Box(xs[0], ys[0], (double)xs[1] - xs[0], (double)ys[1] - ys[0]);
    }
}
