using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace PoorMansText;

internal sealed class ReceiptCanvas : FrameworkElement
{
    private BitmapSource? bitmap;
    private ReceiptPage? page;
    private ReceiptRectangle[] words = [];
    private ReceiptRectangle[] marks = [];
    private ReceiptRectangle? selection;
    private ReceiptRectangle? dragging;
    private Point? start;
    private int keyboardWord = -1;
    private double zoom = 1;

    internal ScrollViewer Viewport { get; }
    internal event Action<ReceiptRectangle?>? RegionSelected;

    internal ReceiptCanvas(string title, string help)
    {
        Focusable = true;
        ClipToBounds = true;
        HorizontalAlignment = HorizontalAlignment.Center;
        VerticalAlignment = VerticalAlignment.Center;
        RenderOptions.SetBitmapScalingMode(this, BitmapScalingMode.HighQuality);
        AutomationProperties.SetAutomationId(this, "receiptCanvas");
        AutomationProperties.SetName(this, title);
        AutomationProperties.SetHelpText(this, help);
        Viewport = new ScrollViewer
        {
            Content = this,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            VerticalContentAlignment = VerticalAlignment.Top,
            Focusable = false,
        };
        Viewport.Background = DialogAppearance.DocumentArea;
        Viewport.SizeChanged += (_, _) => Resize();
    }

    internal void Present(BitmapSource source, ReceiptPage geometry, ReceiptRectangle[] pageWords)
    {
        bitmap = source;
        page = geometry;
        words = pageWords;
        selection = null;
        keyboardWord = -1;
        start = null;
        dragging = null;
        marks = [];
        Viewport.ScrollToHome();
        Resize();
    }

    internal void Clear()
    {
        bitmap = null;
        page = null;
        words = [];
        marks = [];
        start = null;
        selection = null;
        dragging = null;
        if (IsMouseCaptured)
            ReleaseMouseCapture();
        Resize();
    }

    internal void SetOverlay(ReceiptRectangle? selected, IEnumerable<ReceiptRectangle> evidence)
    {
        selection = selected;
        marks = evidence.Where(rectangle => rectangle.IsValid).ToArray();
        InvalidateVisual();
    }

    internal void ChangeZoom(int direction)
    {
        zoom = direction == 0 ? 1 : Math.Clamp(zoom * (direction > 0 ? 1.25 : .8), .3, 5);
        Resize();
    }

    internal void Reveal(ReceiptRectangle rectangle)
    {
        if (page == null)
            return;
        var relative = page.ToDisplay(rectangle);
        Viewport.ScrollToHorizontalOffset((relative.X + relative.Width / 2) * ActualWidth - Viewport.ViewportWidth / 2);
        Viewport.ScrollToVerticalOffset((relative.Y + relative.Height / 2) * ActualHeight - Viewport.ViewportHeight / 2);
    }

    private void Resize()
    {
        if (bitmap == null)
        {
            Width = Height = 0;
        }
        else
        {
            double width = Math.Max(1, Viewport.ActualWidth - SystemParameters.VerticalScrollBarWidth - 8);
            double scale = width / bitmap.PixelWidth * zoom;
            Width = bitmap.PixelWidth * scale;
            Height = bitmap.PixelHeight * scale;
        }
        InvalidateVisual();
    }

    protected override void OnRender(DrawingContext drawing)
    {
        base.OnRender(drawing);
        if (bitmap == null || page == null)
            return;
        drawing.DrawImage(bitmap, new Rect(0, 0, ActualWidth, ActualHeight));
        foreach (var mark in marks)
            DrawOverlay(drawing, mark, Color.FromArgb(65, 255, 174, 0), Colors.DarkGoldenrod);
        if ((dragging ?? selection) is { } selected)
            DrawOverlay(drawing, selected, Color.FromArgb(60, 16, 108, 244), Color.FromRgb(16, 90, 211));
        if (IsKeyboardFocused)
            drawing.DrawRectangle(null, new Pen(SystemColors.HighlightBrush, 1), new Rect(0.5, 0.5,
                Math.Max(0, ActualWidth - 1), Math.Max(0, ActualHeight - 1)));
    }

    private void DrawOverlay(DrawingContext drawing, ReceiptRectangle overlay, Color fill, Color outline)
    {
        if (page == null || !overlay.IsValid)
            return;
        var rectangle = page.ToDisplay(overlay);
        drawing.DrawRectangle(new SolidColorBrush(fill), new Pen(new SolidColorBrush(outline), 1.5),
            new Rect(rectangle.X * ActualWidth, rectangle.Y * ActualHeight,
                rectangle.Width * ActualWidth, rectangle.Height * ActualHeight));
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        if (!IsEnabled || page == null || ActualWidth <= 0 || ActualHeight <= 0)
            return;
        Focus();
        start = e.GetPosition(this);
        CaptureMouse();
        e.Handled = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        if (start is not { } point || !IsMouseCaptured)
            return;
        dragging = Region(point, e.GetPosition(this), click: false);
        InvalidateVisual();
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        if (start is not { } point)
            return;
        var end = e.GetPosition(this);
        var rectangle = Region(point, end, click: (point - end).Length < 3);
        start = null;
        dragging = null;
        ReleaseMouseCapture();
        RegionSelected?.Invoke(rectangle);
        e.Handled = true;
    }

    protected override void OnLostMouseCapture(MouseEventArgs e)
    {
        start = null;
        dragging = null;
        InvalidateVisual();
        base.OnLostMouseCapture(e);
    }

    private ReceiptRectangle? Region(Point first, Point last, bool click)
    {
        if (page == null || ActualWidth <= 0 || ActualHeight <= 0)
            return null;
        ReceiptPoint Normalize(Point point) =>
            new(Math.Clamp(point.X / ActualWidth, 0, 1), Math.Clamp(point.Y / ActualHeight, 0, 1));
        var origin = page.ToDocument(Normalize(first));
        if (click)
        {
            int index = Array.FindIndex(words, word => word.Contains(origin));
            if (index < 0)
                return null;
            keyboardWord = index;
            return words[index];
        }
        var region = ReceiptRectangle.Between(origin, page.ToDocument(Normalize(last)));
        return region.IsValid ? region : null;
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        if (words.Length > 0 && e.Key is Key.Left or Key.Up or Key.Right or Key.Down)
        {
            int direction = e.Key is Key.Left or Key.Up ? -1 : 1;
            keyboardWord = Math.Clamp(keyboardWord + direction, 0, words.Length - 1);
            var word = words[keyboardWord];
            RegionSelected?.Invoke(word);
            Reveal(word);
            e.Handled = true;
        }
        else if (e.Key == Key.Escape)
        {
            RegionSelected?.Invoke(null);
            e.Handled = true;
        }
        base.OnKeyDown(e);
    }

    protected override void OnGotKeyboardFocus(KeyboardFocusChangedEventArgs e) { InvalidateVisual(); base.OnGotKeyboardFocus(e); }
    protected override void OnLostKeyboardFocus(KeyboardFocusChangedEventArgs e) { InvalidateVisual(); base.OnLostKeyboardFocus(e); }
    protected override AutomationPeer OnCreateAutomationPeer() => new CanvasPeer(this);

    private sealed class CanvasPeer(ReceiptCanvas owner) : FrameworkElementAutomationPeer(owner)
    {
        protected override string GetClassNameCore() => nameof(ReceiptCanvas);
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Pane;
    }
}
