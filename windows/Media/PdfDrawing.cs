using System.Runtime.InteropServices;

// PDFium liefert nur Messdaten. Welche Linien ein Gitter belegen und
// welche Zellen lesbar sind, entscheidet der gemeinsame Swift-Renderer.
internal static class PdfDrawing
{
    private const string Library = "pdfium.dll";

    [DllImport(Library, ExactSpelling = true)]
    internal static extern double FPDFText_GetFontSize(IntPtr text, int index);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFText_GetFontWeight(IntPtr text, int index);
    [DllImport(Library, ExactSpelling = true)]
    private static extern int FPDFPath_CountSegments(IntPtr path);
    [DllImport(Library, ExactSpelling = true)]
    private static extern IntPtr FPDFPath_GetPathSegment(IntPtr path, int index);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFPathSegment_GetType(IntPtr segment);
    [DllImport(Library, ExactSpelling = true)]
    private static extern int FPDFPathSegment_GetClose(IntPtr segment);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFPathSegment_GetPoint(IntPtr segment, out float x, out float y);
    [DllImport(Library, ExactSpelling = true)]
    private static extern int FPDFPath_GetDrawMode(IntPtr path, out int fill, out int stroke);
    [DllImport(Library, ExactSpelling = true)]
    private static extern int FPDFPageObj_GetStrokeWidth(IntPtr item, out float width);

    internal static List<Box>? ReadInk(IntPtr page, PdfNative.Rect crop)
    {
        int count = PdfNative.FPDFPage_CountObjects(page);
        if (count is < 0 or > 100_000) return null;
        var ink = new List<Box>();
        int remaining = 100_000;
        for (int i = 0; i < count; ++i)
        {
            IntPtr path = PdfNative.FPDFPage_GetObject(page, i);
            if (path == IntPtr.Zero || PdfNative.FPDFPageObj_GetType(path) != 2) continue;
            if (FPDFPath_GetDrawMode(path, out int fill, out int stroke) == 0 ||
                PdfNative.FPDFPageObj_GetMatrix(path, out var m) == 0) continue;
            int total = FPDFPath_CountSegments(path);
            if (total < 0 || total > remaining) return null;
            remaining -= total;
            if (total < 2 || (fill == 0 && stroke == 0)) continue;
            if (FPDFPageObj_GetStrokeWidth(path, out float pen) == 0) continue;
            double thickness = Math.Max(0.1, pen * Math.Max(double.Hypot(m.A, m.B), double.Hypot(m.C, m.D)));
            if (!double.IsFinite(thickness) || thickness > 1000) continue;
            int start = ink.Count;
            bool valid = true, moved = false;
            (double X, double Y) first = default, last = default;
            var corners = new HashSet<(double X, double Y)>();
            for (int j = 0; j < total; ++j)
            {
                IntPtr segment = FPDFPath_GetPathSegment(path, j);
                if (segment == IntPtr.Zero || FPDFPathSegment_GetPoint(segment, out float x, out float y) == 0)
                { valid = false; break; }
                int kind = FPDFPathSegment_GetType(segment);
                double px = (double)m.A * x + (double)m.C * y + m.E - crop.Left;
                double py = (double)m.B * x + (double)m.D * y + m.F - crop.Bottom;
                if (!double.IsFinite(px) || !double.IsFinite(py) || Math.Abs(px) > 1e6 || Math.Abs(py) > 1e6)
                { valid = false; break; }
                if (kind == 2) { first = (px, py); moved = true; }
                else if (kind == 0 && moved) { AddEdge(last, (px, py)); }
                else { valid = false; break; }
                if (stroke == 0) corners.Add((px, py));
                last = (px, py);
                if (FPDFPathSegment_GetClose(segment) != 0) { AddEdge(last, first); last = first; }
                if (ink.Count > 1024) return null;
            }
            if (!valid) ink.RemoveRange(start, ink.Count - start);
            else if (stroke == 0 && corners.Count == 4 && corners.Select(p => p.X).Distinct().Count() == 2 &&
                corners.Select(p => p.Y).Distinct().Count() == 2)
            {
                double x = corners.Min(p => p.X), y = corners.Min(p => p.Y);
                ink.Add(new Box(x, y, corners.Max(p => p.X) - x, corners.Max(p => p.Y) - y));
                if (ink.Count > 1024) return null;
            }

            void AddEdge((double X, double Y) a, (double X, double Y) b)
            {
                if (stroke == 0 || (a.X != b.X && a.Y != b.Y) || a == b) return;
                ink.Add(new Box(Math.Min(a.X, b.X) - thickness / 2, Math.Min(a.Y, b.Y) - thickness / 2,
                    Math.Abs(a.X - b.X) + thickness, Math.Abs(a.Y - b.Y) + thickness));
            }
        }
        return ink;
    }
}
