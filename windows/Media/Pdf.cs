using System.Globalization;
using System.IO;
using System.IO.MemoryMappedFiles;
using System.Text;
using System.Windows.Media;
using ClipGeometry = System.Windows.Media.Geometry;
using System.Windows.Media.Imaging;

internal sealed unsafe partial class Pdf : IDisposable
{
    internal sealed class Encrypted : Exception { }

    private const double PointsPerMillimeter = 72.0 / 25.4;
    private const int MaximumReceiptSourceBytes = 64 * 1024 * 1024;
    private const int MaximumPageCharacters = 100_000;
    private const int MaximumReceiptCharacters = 1_000_000;
    private const int MaximumTextCharacters = 16_000_000;
    private const int MaximumGraphicsObjects = 100_000;
    private const int MaximumFormDepth = 16;

    private readonly FileStream source;
    private MemoryMappedFile? mapping;
    private MemoryMappedViewAccessor? view;
    private bool pointerAcquired;
    private bool libraryInitialized;
    private IntPtr document;
    private readonly int count;

    internal Pdf(string path, bool allowEncrypted = false)
    {
        source = Program.OpenLocalSnapshot(path);
        try
        {
            Span<byte> prefix = stackalloc byte[1024];
            int length = source.ReadAtLeast(prefix, prefix.Length, throwOnEndOfStream: false);
            if (prefix[..length].IndexOf("%PDF-"u8) < 0)
                throw new InvalidDataException("The PDF signature is missing.");
            mapping = MemoryMappedFile.CreateFromFile(source, null, 0, MemoryMappedFileAccess.Read,
                HandleInheritability.None, leaveOpen: true);
            view = mapping.CreateViewAccessor(0, 0, MemoryMappedFileAccess.Read);
            byte* pointer = null;
            view.SafeMemoryMappedViewHandle.AcquirePointer(ref pointer);
            pointerAcquired = true;
            Initialize();
            libraryInitialized = true;
            document = PdfNative.FPDF_LoadMemDocument64((IntPtr)(pointer + view.PointerOffset), (nuint)source.Length, IntPtr.Zero);
            if (document == IntPtr.Zero)
            {
                if (PdfNative.FPDF_GetLastError() == 4) throw new Encrypted();
                throw new InvalidDataException("The PDF is damaged or unreadable.");
            }
            if (!allowEncrypted && PdfNative.FPDF_GetSecurityHandlerRevision(document) >= 0)
                throw new Encrypted();
            count = PdfNative.FPDF_GetPageCount(document);
            if (count < 1 || count > Program.MaximumPages)
                throw new InvalidDataException("The PDF must contain between 1 and 1000 pages.");
        }
        catch
        {
            Dispose();
            throw;
        }
    }

    private static void Initialize()
    {
        PdfNative.FPDF_InitLibrary();
        try
        {
            const uint machineTimeAccess = 0;
            PdfNative.FPDF_SetSandBoxPolicy(machineTimeAccess, 0);
        }
        catch
        {
            PdfNative.FPDF_DestroyLibrary();
            throw;
        }
    }

    internal static object ValidateAttachment(string path)
    {
        try
        {
            using var pdf = new Pdf(path, allowEncrypted: true);
            return new { Valid = true, Encrypted = PdfNative.FPDF_GetSecurityHandlerRevision(pdf.document) >= 0 };
        }
        catch (Encrypted)
        {
            // Der Win-Viewer importiert das Original als Beleg zum ENEX-Eintrag,
            // selbst wenn der Inhalt erst nach einer Kennworteingabe sichtbar wird.
            return new { Valid = true, Encrypted = true };
        }
    }

    internal static object Probe()
    {
        Initialize();
        PdfNative.FPDF_DestroyLibrary();
        return new { Version = 1 };
    }

    public void Dispose()
    {
        if (document != IntPtr.Zero)
        {
            PdfNative.FPDF_CloseDocument(document);
            document = IntPtr.Zero;
        }
        if (libraryInitialized)
        {
            PdfNative.FPDF_DestroyLibrary();
            libraryInitialized = false;
        }
        if (pointerAcquired)
        {
            view!.SafeMemoryMappedViewHandle.ReleasePointer();
            pointerAcquired = false;
        }
        view?.Dispose();
        mapping?.Dispose();
        source.Dispose();
    }

    private sealed record PageInfo(int Number, string? Label, double Width, double Height);
    private sealed record Geometry(Box Bounds, int Rotation);
    private sealed record ReceiptWord(string Text, Box Rectangle, int Line, bool FollowsRotation);
    private sealed record ReceiptPage(Geometry Geometry, double PointsPerMillimeter, int CharacterCount, List<ReceiptWord> Words);
    private sealed record TextLine(string Text, Box Bounds, double? FontSize, bool IsBold);
    private sealed record TextGeometry(double Width, double Height, List<TextLine> Lines, List<Box>? Ink);
    private sealed record TextPage(int Number, string Text, bool UnicodeMissing, bool HasGraphics, bool ScanCandidate,
        TextGeometry? Geometry, List<Annotation> Annotations);
    private delegate uint NativeString(IntPtr buffer, uint length);

    internal object Inspect(int limit)
    {
        var pages = new List<PageInfo>();
        for (int index = 0; index < Math.Min(count, limit); index++)
        {
            if (PdfNative.FPDF_GetPageSizeByIndexF(document, index, out var size) == 0
                || !UsableSize(size.Width, size.Height))
                throw new InvalidDataException("A PDF page has invalid dimensions.");
            string? label = ReadNativeString((ptr, length) => PdfNative.FPDF_GetPageLabel(document, index, ptr, length));
            pages.Add(new PageInfo(index + 1, label, size.Width, size.Height));
        }
        var metadata = new
        {
            Title = Metadata("Title"), Author = Metadata("Author"), Subject = Metadata("Subject"),
            Keywords = (Metadata("Keywords") ?? "").Split([',', ';'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
        };
        return new { PageCount = count, Pages = pages, Metadata = metadata, HasAttachments = PdfNative.FPDFDoc_GetAttachmentCount(document) > 0 };
    }

    private string? Metadata(string name) =>
        ReadNativeString((ptr, length) => PdfNative.FPDF_GetMetaText(document, name, ptr, length));

    private static string? ReadNativeString(NativeString read)
    {
        uint size = read(IntPtr.Zero, 0);
        if (size < 4 || size > 8192 || size % 2 != 0) return null;
        var bytes = new byte[size];
        fixed (byte* pointer = bytes)
            if (read((IntPtr)pointer, size) != size) return null;
        return Encoding.Unicode.GetString(bytes, 0, bytes.Length - 2);
    }

    private T WithPage<T>(int number, Func<IntPtr, T> action)
    {
        if (number < 1 || number > count) throw new InvalidDataException("The selected PDF page does not exist.");
        IntPtr page = PdfNative.FPDF_LoadPage(document, number - 1);
        if (page == IntPtr.Zero) throw new InvalidDataException("A PDF page could not be loaded.");
        try { return action(page); }
        finally { PdfNative.FPDF_ClosePage(page); }
    }

    internal object Extract(int[]? indices, bool receipt)
    {
        if (receipt && source.Length > MaximumReceiptSourceBytes)
            throw new InvalidDataException("The receipt PDF exceeds its 64 MiB limit.");
        int remainingBytes = 128 * 1024 * 1024;
        int remainingChars = receipt ? MaximumReceiptCharacters : MaximumTextCharacters;
        int[] selected = indices ?? Enumerable.Range(1, count).ToArray();
        foreach (int number in selected)
        {
            WithPage(number, page =>
            {
                IntPtr text = PdfNative.FPDFText_LoadPage(page);
                if (text == IntPtr.Zero)
                    throw new InvalidDataException("The PDF text layer could not be read.");
                try
                {
                    int characters = PdfNative.FPDFText_CountChars(text);
                    if (characters < 0 || characters > Math.Min(remainingChars, MaximumPageCharacters))
                        throw new InvalidDataException("The PDF exceeds its text extraction limit.");
                    remainingChars -= characters;
                    remainingBytes -= receipt
                        ? Program.WritePage("receipt", number, ReadReceipt(page, text, characters), remainingBytes)
                        : Program.WritePage("page", number, ReadText(page, text, characters, number), remainingBytes);
                    return true;
                }
                finally { PdfNative.FPDFText_ClosePage(text); }
            });
        }
        return new { PageCount = count, Indices = selected };
    }

    private TextPage ReadText(IntPtr page, IntPtr text, int count, int number)
    {
        var result = new StringBuilder(count);
        bool missing = false;
        for (int index = 0; index < count; index++)
        {
            uint value = PdfNative.FPDFText_GetUnicode(text, index);
            if (value == 0 || !Rune.TryCreate(value, out Rune rune))
            {
                missing = true;
                rune = Rune.ReplacementChar;
            }
            result.Append(rune.ToString());
        }
        var (graphics, scanCandidate) = ReadGraphics(page);
        int annotations = PdfNative.FPDFPage_GetAnnotCount(page);
        var glyphs = annotations > 0 && !missing ? new List<AnnotationGlyph>(count) : null;
        var geometry = missing ? null : ReadTextGeometry(page, text, count, glyphs);
        return new TextPage(number, result.ToString(), missing, graphics, scanCandidate,
            geometry, ReadAnnotations(page, annotations, geometry == null ? null : glyphs));
    }

    private static (bool HasGraphics, bool ScanCandidate) ReadGraphics(IntPtr page)
    {
        const int textObject = 1, imageObject = 3, formObject = 5;
        int objects = PdfNative.FPDFPage_CountObjects(page);
        if (objects is < 0 or > MaximumGraphicsObjects)
            throw new InvalidDataException("A PDF page exceeds its graphics inspection limit.");
        bool graphics = false;
        int remaining = MaximumGraphicsObjects - objects;
        if (PdfNative.FPDF_GetPageBoundingBox(page, out var crop) == 0 ||
            !UsableSize(crop.Right - crop.Left, crop.Top - crop.Bottom)) return (true, false);
        var bounds = new System.Windows.Rect(crop.Left, crop.Bottom, crop.Right - crop.Left, crop.Top - crop.Bottom);
        var pageClip = new RectangleGeometry(bounds);
        double minimumArea = bounds.Width * bounds.Height * 0.25;
        int clipBudget = MaximumGraphicsObjects;
        for (int index = 0; index < objects; index++)
        {
            IntPtr item = PdfNative.FPDFPage_GetObject(page, index);
            if (item == IntPtr.Zero) continue;
            int type = PdfNative.FPDFPageObj_GetType(item);
            graphics |= type != textObject;
            if (IsScanCandidate(item, type, Matrix.Identity, pageClip, depth: 0))
                return (true, true);
        }
        return (graphics, false);

        bool IsScanCandidate(IntPtr item, int type, Matrix parent, ClipGeometry visible, int depth)
        {
            if (type != imageObject && (type != formObject || depth >= MaximumFormDepth || remaining == 0))
                return false;
            if (PdfNative.FPDFPageObj_GetMatrix(item, out var m) == 0) return false;
            // Die Kindmatrix führt in das Koordinatensystem des Forms. Erst
            // danach folgt die Transformation der übergeordneten Forms.
            Matrix matrix = new(m.A, m.B, m.C, m.D, m.E, m.F);
            matrix.Append(parent);
            // PDFium liefert den Objektbeschnitt (einschließlich Form-BBox)
            // im Elternraum. Er gilt für alle darunterliegenden Bilder.
            static bool Usable(double coordinate) => double.IsFinite(coordinate) && Math.Abs(coordinate) <= 1e6;
            if (!Usable(matrix.OffsetX) || !Usable(matrix.OffsetY) ||
                !Usable(matrix.M11) || !Usable(matrix.M12) || !Usable(matrix.M21) || !Usable(matrix.M22) ||
                (type == imageObject && Math.Abs(matrix.Determinant) < minimumArea)) return false;
            var clip = PdfNative.FPDFPageObj_GetClipPath(item);
            int paths = clip == IntPtr.Zero ? 0 : PdfNative.FPDFClipPath_CountPaths(clip);
            // Bei einem Objekt ohne Clip-Daten liefert PDFium auch für
            // einen gültigen Handle -1. Der Elternbeschnitt gilt weiter.
            if (paths > clipBudget) return false;
            for (int path = 0; path < paths; path++)
            {
                int count = PdfNative.FPDFClipPath_CountPathSegments(clip, path);
                if (count < 3 || count > Math.Min(clipBudget, 1024)) return false;
                clipBudget -= count;
                // PDFium veröffentlicht W bzw. W* nicht. Nur die Fläche,
                // die unter beiden Füllregeln sichtbar ist, gilt als Scan-Beleg.
                var shape = new StreamGeometry { FillRule = FillRule.Nonzero };
                using (var context = shape.Open())
                {
                    for (int i = 0; i < count; i++)
                    {
                        if (!ReadSegment(i, out var point, out int kind)) return false;
                        if (kind == 2) context.BeginFigure(point, true, true);
                        else if (kind == 0 && i > 0) context.LineTo(point, true, false);
                        else if (kind == 1 && i > 0 && i + 2 < count &&
                            ReadSegment(i + 1, out var control, out int second) && second == 1 &&
                            ReadSegment(i + 2, out var end, out int third) && third == 1)
                        {
                            context.BezierTo(point, control, end, true, false);
                            i += 2;
                        }
                        else return false;
                    }
                }
                var evenOdd = shape.Clone();
                evenOdd.FillRule = FillRule.EvenOdd;
                visible = ClipGeometry.Combine(visible, shape, GeometryCombineMode.Intersect, null);
                visible = ClipGeometry.Combine(visible, evenOdd, GeometryCombineMode.Intersect, null);
                if (visible.IsEmpty()) return false;

                bool ReadSegment(int index, out System.Windows.Point point, out int kind)
                {
                    point = default;
                    kind = -1;
                    var segment = PdfNative.FPDFClipPath_GetPathSegment(clip, path, index);
                    if (segment == IntPtr.Zero || PdfDrawing.FPDFPathSegment_GetPoint(segment, out float x, out float y) == 0)
                        return false;
                    point = parent.Transform(new System.Windows.Point(x, y));
                    kind = PdfDrawing.FPDFPathSegment_GetType(segment);
                    return Usable(point.X) && Usable(point.Y);
                }
            }
            if (type == imageObject)
            {
                var image = new RectangleGeometry(new System.Windows.Rect(0, 0, 1, 1), 0, 0, new MatrixTransform(matrix));
                double area = ClipGeometry.Combine(visible, image, GeometryCombineMode.Intersect, null).GetArea();
                return double.IsFinite(area) && area >= minimumArea;
            }

            int children = PdfNative.FPDFFormObj_CountObjects(item);
            for (int index = 0; index < children && remaining > 0; index++)
            {
                remaining--;
                IntPtr child = PdfNative.FPDFFormObj_GetObject(item, index);
                if (child != IntPtr.Zero && IsScanCandidate(child, PdfNative.FPDFPageObj_GetType(child), matrix, visible, depth + 1))
                    return true;
            }
            return false;
        }
    }

    // Die OCR arbeitet in der sichtbaren Seitenausrichtung. PDFium liefert
    // Glyphen dagegen in ungedrehten PDF-Koordinaten mit Ursprung links unten.
    private static TextGeometry? ReadTextGeometry(IntPtr page, IntPtr text, int count, List<AnnotationGlyph>? glyphs)
    {
        int rotation = PdfNative.FPDFPage_GetRotation(page);
        if (rotation is < 0 or > 3 || PdfNative.FPDF_GetPageBoundingBox(page, out var rect) == 0)
            return null;
        double width = (double)rect.Right - rect.Left, height = (double)rect.Top - rect.Bottom;
        if (!UsableSize(width, height)) return null;
        var lines = new List<TextLine>();
        var value = new StringBuilder();
        Box? bounds = null;
        double? size = null;
        bool uniform = true, bold = true;
        void Finish()
        {
            if (bounds != null)
                lines.Add(new TextLine(value.ToString().Trim(), bounds, uniform ? size : null, bold));
            size = null;
            uniform = bold = true;
            value.Clear();
            bounds = null;
        }

        for (int index = 0; index < count; ++index)
        {
            uint code = PdfNative.FPDFText_GetUnicode(text, index);
            if (!Rune.TryCreate(code, out var rune)) return null;
            if (Rune.IsWhiteSpace(rune)) glyphs?.Add(new(rune, null));
            if (code is 10 or 11 or 12 or 13 or 0x85 or 0x2028 or 0x2029) { Finish(); continue; }
            if (Rune.IsWhiteSpace(rune)) { value.Append(rune.ToString()); continue; }
            if (PdfNative.FPDFText_GetCharBox(text, index, out double left, out double right,
                    out double bottom, out double top) == 0) return null;
            double x = left - rect.Left, y = bottom - rect.Bottom, w = right - left, h = top - bottom;
            if (!UsableSize(w, h) || !double.IsFinite(x) || !double.IsFinite(y)
                || x < -0.01 || y < -0.01 || x + w > width + 0.01 || y + h > height + 0.01)
                return null;
            // Annotationsrechtecke und Glyphen liegen vor Drehung und
            // Beschnitt im selben Koordinatensystem des Quelldokuments.
            glyphs?.Add(new(rune, new Box(left, bottom, w, h)));
            Box glyph = rotation switch
            {
                1 => new(y, width - x - w, h, w),
                2 => new(width - x - w, height - y - h, w, h),
                3 => new(height - y - h, x, h, w),
                _ => new(x, y, w, h)
            };
            // PDFium verbindet auch weit entfernte Tabellenzellen mit einem
            // synthetischen Leerzeichen. Dieselbe Lückengrenze wie bei PDFKit.
            if (rotation == 0 && bounds != null && glyph.X - bounds.Right > Math.Max(12, glyph.Height * 1.5))
                Finish();
            double points = PdfDrawing.FPDFText_GetFontSize(text, index);
            if (!double.IsFinite(points) || points is <= 0 or > 1000) uniform = false;
            else if (size == null) size = Math.Round(points, 2);
            else if (Math.Abs(size.Value - points) > 0.05) uniform = false;
            bold &= PdfDrawing.FPDFText_GetFontWeight(text, index) >= 600;
            bounds = bounds == null ? glyph : Box.Enclosing(bounds, glyph);
            value.Append(rune.ToString());
            if (lines.Count > 10_000) return null;
        }
        Finish();
        var ink = rotation == 0 ? PdfDrawing.ReadInk(page, rect) : null;
        return rotation % 2 == 0 ? new(width, height, lines, ink) : new(height, width, lines, ink);
    }

    private static ReceiptPage ReadReceipt(IntPtr page, IntPtr text, int count)
    {
        int rotation = PdfNative.FPDFPage_GetRotation(page);
        if (rotation is < 0 or > 3 || PdfNative.FPDF_GetPageBoundingBox(page, out var rect) == 0)
            throw new InvalidDataException("A receipt PDF page has invalid geometry.");
        var crop = CreateBox(rect.Left, rect.Bottom, rect.Right, rect.Top);
        Box media = PdfNative.FPDFPage_GetMediaBox(page, out float left, out float bottom, out float right, out float top) != 0
            ? CreateBox(left, bottom, right, top) : crop;
        var words = new List<ReceiptWord>();
        var value = new StringBuilder();
        Box? bounds = null;
        Box? previous = null;
        bool followsRotation = false;
        int line = 0;

        void Finish()
        {
            if (bounds is null) return;
            bool verticalText = followsRotation && (rotation is 1 or 3);
            double glyphHeight = verticalText ? bounds.Width : bounds.Height;
            double horizontalMargin = verticalText ? glyphHeight * 0.75 : Math.Max(12, glyphHeight * 1.5);
            double verticalMargin = verticalText ? Math.Max(12, glyphHeight * 1.5) : glyphHeight * 0.75;
            if ((crop.X > media.X && bounds.X - crop.X < horizontalMargin)
                || (crop.Right < media.Right && crop.Right - bounds.Right < horizontalMargin)
                || (crop.Y > media.Y && bounds.Y - crop.Y < verticalMargin)
                || (crop.Top < media.Top && crop.Top - bounds.Top < verticalMargin))
                throw new InvalidDataException("The PDF crop boundary is too close to embedded text for reliable extraction.");
            words.Add(new ReceiptWord(value.ToString(), bounds.DividedBy(PointsPerMillimeter), line, followsRotation));
            followsRotation = false;
            value.Clear();
            bounds = null;
        }

        for (int index = 0; index < count; index++)
        {
            uint code = PdfNative.FPDFText_GetUnicode(text, index);
            if (code == 0 || !Rune.TryCreate(code, out Rune rune))
                throw new InvalidDataException("The PDF contains text without a Unicode mapping.");
            if (Rune.IsWhiteSpace(rune))
            {
                Finish();
                if (code is 10 or 11 or 12 or 13 or 0x85 or 0x2028 or 0x2029)
                {
                    previous = null;
                    line++;
                }
                continue;
            }
            if (PdfNative.FPDFText_GetCharBox(text, index, out double x1, out double x2, out double y1, out double y2) == 0)
                throw new InvalidDataException("The PDF contains unusable glyph bounds.");
            if (x1 == x2 && y1 == y2 && bounds is not null
                && Rune.GetUnicodeCategory(rune) is UnicodeCategory.NonSpacingMark or UnicodeCategory.EnclosingMark)
            {
                value.Append(rune.ToString());
                continue;
            }
            var glyph = CreateBox(x1, y1, x2, y2);
            if (glyph.X >= crop.Right || glyph.Right <= crop.X || glyph.Y >= crop.Top || glyph.Top <= crop.Y)
            {
                Finish();
                previous = null;
                line++;
                continue;
            }
            const double tolerance = 0.001;
            if (glyph.X < crop.X - tolerance || glyph.Right > crop.Right + tolerance
                || glyph.Y < crop.Y - tolerance || glyph.Top > crop.Top + tolerance)
                throw new InvalidDataException("The PDF crop boundary cuts through embedded text.");
            // Für die Maske zählen die typografischen Zeichenflächen. Der
            // schwankende Farbrand einzelner Ziffern verschiebt sonst eine
            // gemeinsam gesetzte Zeile und vertauscht gleichrangige Treffer.
            if (PdfNative.FPDFText_GetLooseCharBox(text, index, out var area) != 0 &&
                area.Left >= crop.X && area.Right <= crop.Right && area.Right > area.Left &&
                area.Bottom >= crop.Y && area.Top <= crop.Top && area.Top > area.Bottom &&
                area.Left < glyph.Right && area.Right > glyph.X && area.Top > glyph.Y && area.Bottom < glyph.Top)
                glyph = CreateBox(area.Left, area.Bottom, area.Right, area.Top);
            if (previous is not null)
            {
                double dx = Math.Abs(glyph.X + glyph.Right - previous.X - previous.Right) / 2;
                double dy = Math.Abs(glyph.Y + glyph.Top - previous.Y - previous.Top) / 2;
                // Aufrecht sichtbare Wörter können im PDF entlang der Y-Achse laufen.
                bool vertical = (rotation is 1 or 3) && dy > dx && dx <= Math.Min(glyph.Width, previous.Width) * 0.5;
                double height = vertical ? Math.Max(previous.Width, glyph.Width) : Math.Max(previous.Height, glyph.Height);
                double gap = vertical ? Math.Max(glyph.Y - previous.Top, previous.Y - glyph.Top)
                    : Math.Max(glyph.X - previous.Right, previous.X - glyph.Right);
                if (gap > Math.Max(12, height * 1.5) || (vertical ? dx : dy) > height * 0.75)
                {
                    Finish();
                    line++;
                }
                else if (gap > Math.Max(4, height * 0.6))
                {
                    Finish();
                }
                bool reversed = rotation == 2 && glyph.X + glyph.Right < previous.X + previous.Right && dx > dy;
                if (value.Length > 0 && (vertical || reversed)) followsRotation = true;
            }
            value.Append(rune.ToString());
            bounds = bounds is null ? glyph : Box.Enclosing(bounds, glyph);
            previous = glyph;
        }
        Finish();
        return new ReceiptPage(new Geometry(crop.DividedBy(PointsPerMillimeter), rotation * 90), PointsPerMillimeter, count, words);
    }

    private static Box CreateBox(double x1, double y1, double x2, double y2)
    {
        if (!double.IsFinite(x1) || !double.IsFinite(y1) || !double.IsFinite(x2) || !double.IsFinite(y2)
            || Math.Max(Math.Max(Math.Abs(x1), Math.Abs(x2)), Math.Max(Math.Abs(y1), Math.Abs(y2))) > 1_000_000
            || x2 <= x1 || y2 <= y1)
            throw new InvalidDataException("The PDF contains unusable coordinate bounds.");
        return new Box(x1, y1, x2 - x1, y2 - y1);
    }

    private static bool UsableSize(double width, double height) =>
        double.IsFinite(width) && double.IsFinite(height) && width is > 0 and <= 1_000_000 && height is > 0 and <= 1_000_000;

    internal RasterResult Render(int number, bool preview)
    {
        return WithPage(number, page =>
        {
            double pageWidth = PdfNative.FPDF_GetPageWidthF(page);
            double pageHeight = PdfNative.FPDF_GetPageHeightF(page);
            if (!UsableSize(pageWidth, pageHeight))
                throw new InvalidDataException("A PDF page has invalid raster dimensions.");
            int edge = preview ? 1024 : 4000;
            double nativeScale = preview ? 1 : 300.0 / 72;
            double scale = Math.Min(nativeScale, edge / Math.Max(pageWidth, pageHeight));
            int width = Math.Clamp((int)Math.Round(pageWidth * scale), 1, edge);
            int height = Math.Clamp((int)Math.Round(pageHeight * scale), 1, edge);
            var pixels = new byte[width * height * 4];
            fixed (byte* pointer = pixels)
            {
                const int bgrx = 3;
                IntPtr bitmap = PdfNative.FPDFBitmap_CreateEx(width, height, bgrx, (IntPtr)pointer, width * 4);
                if (bitmap == IntPtr.Zero) throw new OutOfMemoryException();
                try
                {
                    if (PdfNative.FPDFBitmap_FillRect(bitmap, 0, 0, width, height, 0xffffffff) == 0)
                        throw new InvalidDataException("The PDF page raster could not be initialized.");
                    // Keine Form-Umgebung, Annotations-Flags oder Aktionseinstiege.
                    const int boundedImageCache = 0x200;
                    const int printing = 0x800;
                    PdfNative.FPDF_RenderPageBitmap(bitmap, page, 0, 0, width, height, 0, printing | boundedImageCache);
                }
                finally { PdfNative.FPDFBitmap_Destroy(bitmap); }
            }
            double dpi = preview ? 96 : Math.Clamp(72 * scale, 1, 300);
            var image = BitmapSource.Create(width, height, dpi, dpi, PixelFormats.Bgr32, null, pixels, width * 4);
            Raster.WritePng(image);
            return new RasterResult(number, count, width, height, scale < nativeScale);
        });
    }
}
