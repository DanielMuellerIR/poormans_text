using System.IO;
using System.Text;

internal sealed unsafe partial class Pdf
{
    private const int MaximumAnnotations = 8192;
    private const uint MaximumAnnotationFieldBytes = 65536;
    private const int MaximumAnnotationPageBytes = 1024 * 1024;
    private int remainingAnnotationBytes = 8 * 1024 * 1024;
    private int remainingAnnotations = MaximumAnnotations;

    private sealed record Annotation(int Number, int Subtype, Box? Rectangle, string? Contents,
        string? RichText, string? Id, string? Author, string? Created, string? Modified,
        FormField? Field, string? Uri, int? TargetPage, bool UnsupportedAction, bool Incomplete,
        List<string>? TextLines = null);
    private sealed record FormField(string? Name, string? Type, string? Value, string? State, bool Incomplete);

    private List<Annotation> ReadAnnotations(IntPtr page, int count, List<AnnotationGlyph>? glyphs)
    {
        if (count < 0 || count > remainingAnnotations)
            throw new InvalidDataException("The selected PDF pages exceed the annotation count limit.");
        remainingAnnotations -= count;
        var annotations = new List<Annotation>(count);
        int pageBytes = Math.Min(remainingAnnotationBytes, MaximumAnnotationPageBytes);
        int budget = pageBytes;
        int excerptBytes = Math.Min(remainingExcerptBytes, MaximumAnnotationPageBytes);
        for (int index = 0; index < count; index++)
        {
            IntPtr annotation = PdfNative.FPDFPage_GetAnnot(page, index);
            if (annotation == IntPtr.Zero)
            {
                annotations.Add(new(index + 1, 0, null, null, null, null, null, null, null,
                    null, null, null, false, true));
                continue;
            }
            try
            {
                var entry = ReadAnnotation(annotation, index + 1, ref budget);
                if (glyphs != null && entry.Rectangle != null && entry.Subtype is 1 or 2 or 3 or 9 or 10 or 11 or 12)
                    entry = entry with { TextLines = SelectedLines(annotation, entry.Rectangle, glyphs, ref excerptBytes) };
                annotations.Add(entry);
            }
            finally { PdfNative.FPDFPage_CloseAnnot(annotation); }
        }
        remainingAnnotationBytes -= pageBytes - budget;
        return annotations;
    }

    private Annotation ReadAnnotation(IntPtr annotation, int number, ref int budget)
    {
        const int linkType = 2, widgetType = 20;
        int subtype = PdfNative.FPDFAnnot_GetSubtype(annotation);
        Box? rectangle = null;
        if (PdfNative.FPDFAnnot_GetRect(annotation, out var rect) != 0
            && UsableSize((double)rect.Right - rect.Left, (double)rect.Top - rect.Bottom)
            && Math.Abs(rect.Left) <= 1_000_000 && Math.Abs(rect.Bottom) <= 1_000_000
            && Math.Abs(rect.Right) <= 1_000_000 && Math.Abs(rect.Top) <= 1_000_000)
            rectangle = new(rect.Left, rect.Bottom, (double)rect.Right - rect.Left, (double)rect.Top - rect.Bottom);

        bool incomplete = false;
        string? contents = ReadAnnotationText(annotation, "Contents", ref budget, ref incomplete);
        string? richText = string.IsNullOrEmpty(contents)
            ? ReadAnnotationText(annotation, "RC", ref budget, ref incomplete) : null;
        string? id = ReadAnnotationText(annotation, "NM", ref budget, ref incomplete);
        // /T ist bei Widgets der Feldname.
        string? author = subtype == widgetType ? null : ReadAnnotationText(annotation, "T", ref budget, ref incomplete);
        string? created = ReadAnnotationText(annotation, "CreationDate", ref budget, ref incomplete);
        string? modified = ReadAnnotationText(annotation, "M", ref budget, ref incomplete);
        FormField? field = null;
        string? uri = null;
        int? targetPage = null;
        bool unsupportedAction = HasAnnotationKey(annotation, "AA");
        if (subtype == widgetType)
            field = ReadFormField(annotation, ref budget, ref unsupportedAction);
        if (subtype == linkType)
        {
            IntPtr link = PdfNative.FPDFAnnot_GetLink(annotation);
            IntPtr action = link == IntPtr.Zero ? IntPtr.Zero : PdfNative.FPDFLink_GetAction(link);
            // PDFium liefert diese Handles als Daten. Aufgerufen werden nur
            // Getter für lokale Seitenreferenzen und gespeicherte URI-Texte.
            const uint goTo = 1, uriAction = 3;
            uint actionType = action == IntPtr.Zero ? 0 : PdfNative.FPDFAction_GetType(action);
            if (actionType == uriAction)
                uri = ReadAnnotationValue(
                    (buffer, length) => PdfNative.FPDFAction_GetURIPath(document, action, buffer, length),
                    ref budget, ref incomplete, wide: false);
            else if (action != IntPtr.Zero && actionType != goTo)
                unsupportedAction = true;
            else if (link != IntPtr.Zero)
            {
                IntPtr destination = actionType == goTo
                    ? PdfNative.FPDFAction_GetDest(document, action)
                    : PdfNative.FPDFLink_GetDest(document, link);
                if (destination != IntPtr.Zero)
                {
                    int index = PdfNative.FPDFDest_GetDestPageIndex(document, destination);
                    if (index >= 0 && index < count) targetPage = index + 1;
                }
                else if (action == IntPtr.Zero && HasAnnotationKey(annotation, "A"))
                    unsupportedAction = true;
            }
        }
        else
            unsupportedAction |= HasAnnotationKey(annotation, "A");
        return new(number, subtype, rectangle, contents, richText, id, author, created, modified,
            field, uri, targetPage, unsupportedAction, incomplete);
    }

    private static FormField ReadFormField(IntPtr widget, ref int budget, ref bool unsupportedAction)
    {
        string? type = null, value = null;
        bool incomplete = false, foundType = false, foundValue = false;
        string? state = ReadAnnotationText(widget, "AS", ref budget, ref incomplete);
        var names = new List<string>();
        IntPtr current = widget;
        try
        {
            // Der öffentliche Getter für verknüpfte Annotationen akzeptiert
            // nur /Type /Annot. Normale Feld-Eltern können daher unlesbar sein.
            for (int depth = 0; depth < 16; depth++)
            {
                string? name = ReadAnnotationText(current, "T", ref budget, ref incomplete);
                if (!string.IsNullOrEmpty(name)) names.Add(name);
                if (!foundType && HasAnnotationKey(current, "FT"))
                {
                    foundType = true;
                    type = ReadAnnotationText(current, "FT", ref budget, ref incomplete);
                }
                if (!foundValue && HasAnnotationKey(current, "V"))
                {
                    foundValue = true;
                    value = ReadAnnotationText(current, "V", ref budget, ref incomplete);
                }
                unsupportedAction |= HasAnnotationKey(current, "A") || HasAnnotationKey(current, "AA");
                if (!HasAnnotationKey(current, "Parent")) break;
                if (depth == 15) { incomplete = true; break; }
                IntPtr parent = PdfNative.FPDFAnnot_GetLinkedAnnot(current, "Parent");
                if (parent == IntPtr.Zero) { incomplete = true; break; }
                if (current != widget) PdfNative.FPDFPage_CloseAnnot(current);
                current = parent;
            }
        }
        finally { if (current != widget) PdfNative.FPDFPage_CloseAnnot(current); }
        names.Reverse();
        return new(names.Count == 0 ? null : string.Join(".", names), type, value, state,
            incomplete || string.IsNullOrEmpty(type) || (!foundValue && string.IsNullOrEmpty(state)));
    }

    private static bool HasAnnotationKey(IntPtr annotation, string key) =>
        PdfNative.FPDFAnnot_HasKey(annotation, key) != 0;

    private static string? ReadAnnotationText(IntPtr annotation, string key, ref int budget, ref bool incomplete)
    {
        if (!HasAnnotationKey(annotation, key)) return null;
        const int stringType = 3, nameType = 4, referenceType = 9;
        int type = PdfNative.FPDFAnnot_GetValueType(annotation, key);
        if (type is not (stringType or nameType or referenceType))
        {
            incomplete = true;
            return null;
        }
        string? value = ReadAnnotationValue(
            (buffer, length) => PdfNative.FPDFAnnot_GetStringValue(annotation, key, buffer, length),
            ref budget, ref incomplete, wide: true);
        if (type == referenceType && string.IsNullOrEmpty(value)) incomplete = true;
        return value;
    }

    private static string? ReadAnnotationValue(NativeString read, ref int budget, ref bool incomplete, bool wide)
    {
        uint size = read(IntPtr.Zero, 0);
        uint terminator = wide ? 2u : 1u;
        if (size < terminator || size > MaximumAnnotationFieldBytes + terminator || size > budget
            || (wide && size % 2 != 0))
        {
            incomplete = true;
            return null;
        }
        var bytes = new byte[size];
        fixed (byte* pointer = bytes)
            if (read((IntPtr)pointer, size) != size)
            {
                incomplete = true;
                return null;
            }
        budget -= bytes.Length;
        int end = bytes.Length - (int)terminator;
        try
        {
            var encoding = wide ? (Encoding)new UnicodeEncoding(false, false, true) : new UTF8Encoding(false, true);
            return encoding.GetString(bytes, 0, end);
        }
        catch (DecoderFallbackException)
        {
            incomplete = true;
            return null;
        }
    }
}
