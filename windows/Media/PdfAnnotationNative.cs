using System.Runtime.InteropServices;

internal static partial class PdfNative
{
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFPage_GetAnnotCount(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFPage_GetAnnot(IntPtr page, int index);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDFPage_CloseAnnot(IntPtr annotation);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFAnnot_GetSubtype(IntPtr annotation);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFAnnot_GetRect(IntPtr annotation, out Rect rect);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern nuint FPDFAnnot_CountAttachmentPoints(IntPtr annotation);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFAnnot_GetAttachmentPoints(IntPtr annotation, nuint index, out Quad points);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFAnnot_HasKey(IntPtr annotation, [MarshalAs(UnmanagedType.LPStr)] string key);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFAnnot_GetValueType(IntPtr annotation, [MarshalAs(UnmanagedType.LPStr)] string key);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern uint FPDFAnnot_GetStringValue(IntPtr annotation,
        [MarshalAs(UnmanagedType.LPStr)] string key, IntPtr buffer, uint bufferSize);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFAnnot_GetLinkedAnnot(IntPtr annotation, [MarshalAs(UnmanagedType.LPStr)] string key);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFAnnot_GetLink(IntPtr annotation);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFLink_GetAction(IntPtr link);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFLink_GetDest(IntPtr document, IntPtr link);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern uint FPDFAction_GetType(IntPtr action);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFAction_GetDest(IntPtr document, IntPtr action);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern uint FPDFAction_GetURIPath(IntPtr document, IntPtr action, IntPtr buffer, uint bufferSize);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFDest_GetDestPageIndex(IntPtr document, IntPtr destination);
}
