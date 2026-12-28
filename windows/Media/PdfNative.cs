using System.IO;
using System.Runtime.InteropServices;

[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory | DllImportSearchPath.System32)]
internal static partial class PdfNative
{
    private const string Library = "pdfium.dll";

    static PdfNative()
    {
        NativeLibrary.SetDllImportResolver(typeof(PdfNative).Assembly, (name, assembly, _) =>
        {
            if (name != Library)
                return IntPtr.Zero;

            string path = Path.Combine(AppContext.BaseDirectory, "Media", Library);
            // Das portable Paket teilt die .NET-Laufzeit mit der GUI. Die
            // nativen PDFium-Abhängigkeiten bleiben in ihrem eigenen Ordner.
            // Ein separat gebauter Medienhelfer lädt weiterhin von nebenan.
            return File.Exists(path) ? NativeLibrary.Load(path, assembly,
                DllImportSearchPath.UseDllDirectoryForDependencies | DllImportSearchPath.System32) : IntPtr.Zero;
        });
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct Size
    {
        internal float Width, Height;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct Rect
    {
        internal float Left, Top, Right, Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct Matrix
    {
        internal float A, B, C, D, E, F;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal struct Quad
    {
        internal float X1, Y1, X2, Y2, X3, Y3, X4, Y4;
    }

    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDF_InitLibrary();
    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDF_DestroyLibrary();
    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDF_SetSandBoxPolicy(uint policy, int enable);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDF_LoadMemDocument64(IntPtr buffer, nuint size, IntPtr password);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern uint FPDF_GetLastError();
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDF_GetSecurityHandlerRevision(IntPtr document);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDF_CloseDocument(IntPtr document);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDF_GetPageCount(IntPtr document);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDF_GetPageSizeByIndexF(IntPtr document, int index, out Size size);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern uint FPDF_GetPageLabel(IntPtr document, int index, IntPtr buffer, uint bufferSize);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern uint FPDF_GetMetaText(IntPtr document, [MarshalAs(UnmanagedType.LPStr)] string key,
        IntPtr buffer, uint bufferSize);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFDoc_GetAttachmentCount(IntPtr document);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDF_LoadPage(IntPtr document, int index);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDF_ClosePage(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern float FPDF_GetPageWidthF(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern float FPDF_GetPageHeightF(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDF_GetPageBoundingBox(IntPtr page, out Rect rect);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFPage_GetMediaBox(IntPtr page, out float left, out float bottom, out float right, out float top);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFPage_GetRotation(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFPage_CountObjects(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFPage_GetObject(IntPtr page, int index);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFPageObj_GetType(IntPtr pageObject);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFPageObj_GetMatrix(IntPtr pageObject, out Matrix matrix);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFPageObj_GetClipPath(IntPtr item);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFClipPath_CountPaths(IntPtr clip);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFClipPath_CountPathSegments(IntPtr clip, int path);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFClipPath_GetPathSegment(IntPtr clip, int path, int segment);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFFormObj_CountObjects(IntPtr formObject);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFFormObj_GetObject(IntPtr formObject, int index);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFText_LoadPage(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDFText_ClosePage(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFText_CountChars(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern uint FPDFText_GetUnicode(IntPtr page, int index);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFText_GetLooseCharBox(IntPtr page, int index, out Rect bounds);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFText_GetCharBox(IntPtr page, int index,
        out double left, out double right, out double bottom, out double top);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFBitmap_CreateEx(int width, int height, int format, IntPtr buffer, int stride);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFBitmap_FillRect(IntPtr bitmap, int left, int top, int width, int height, uint color);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDF_RenderPageBitmap(IntPtr bitmap, IntPtr page, int x, int y, int width, int height,
        int rotation, int flags);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDFBitmap_Destroy(IntPtr bitmap);
}
