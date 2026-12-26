namespace PoorMansText;

internal readonly record struct ReceiptPoint(double X, double Y);

internal readonly record struct ReceiptRectangle(double X, double Y, double Width, double Height)
{
    internal bool IsValid => double.IsFinite(X) && double.IsFinite(Y) && double.IsFinite(X + Width)
        && double.IsFinite(Y + Height) && Width > 0 && Height > 0;

    internal bool Contains(ReceiptPoint point) => point.X >= X && point.X <= X + Width && point.Y >= Y && point.Y <= Y + Height;

    internal static ReceiptRectangle Between(ReceiptPoint first, ReceiptPoint second) =>
        new(Math.Min(first.X, second.X), Math.Min(first.Y, second.Y),
            Math.Abs(second.X - first.X), Math.Abs(second.Y - first.Y));
}

internal sealed record ReceiptPage(ReceiptRectangle Bounds, int Rotation)
{
    internal bool IsValid => Bounds.IsValid && Rotation is 0 or 90 or 180 or 270;

    // Die Millimeter beginnen unten links in der ungedrehten PDF. Das Raster beginnt oben links.
    internal ReceiptPoint ToDocument(ReceiptPoint normalized)
    {
        double x = normalized.X;
        double y = normalized.Y;
        var (u, v) = Rotation switch
        {
            90 => (y, x), 180 => (1 - x, y), 270 => (1 - y, 1 - x), _ => (x, 1 - y),
        };
        return new ReceiptPoint(Bounds.X + u * Bounds.Width, Bounds.Y + v * Bounds.Height);
    }

    private ReceiptPoint ToDisplay(ReceiptPoint point)
    {
        double u = (point.X - Bounds.X) / Bounds.Width;
        double v = (point.Y - Bounds.Y) / Bounds.Height;
        return Rotation switch
        {
            90 => new ReceiptPoint(v, u), 180 => new ReceiptPoint(1 - u, v),
            270 => new ReceiptPoint(1 - v, 1 - u), _ => new ReceiptPoint(u, 1 - v),
        };
    }

    internal ReceiptRectangle ToDisplay(ReceiptRectangle rectangle) => ReceiptRectangle.Between(
        ToDisplay(new ReceiptPoint(rectangle.X, rectangle.Y)),
        ToDisplay(new ReceiptPoint(rectangle.X + rectangle.Width, rectangle.Y + rectangle.Height)));
}
