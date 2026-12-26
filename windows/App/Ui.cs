using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Controls;
using System.Windows.Media;

namespace PoorMansText;

public sealed partial class MainWindow
{
    // Bei gleicher nomineller Größe ist Segoe UI in den kompakten
    // Zeilen etwa fünf Prozent schmaler als die Referenzschrift.
    private const double CompactFontSize = 13.6;

    internal static TextBlock Text(string text, string? color = null, double size = 13, FontWeight? weight = null)
    {
        var block = new TextBlock
        {
            Text = text, TextWrapping = TextWrapping.Wrap, FontSize = size,
            FontWeight = weight ?? FontWeights.Normal, VerticalAlignment = VerticalAlignment.Center,
        };
        if (color != null)
            block.SetResourceReference(TextBlock.ForegroundProperty, color);
        return block;
    }

    internal static TextBlock CenterText(string text, string? color = null, double size = 13,
        FontWeight? weight = null)
    {
        var block = Text(text, color, size, weight);
        block.TextAlignment = TextAlignment.Center;
        return block;
    }

    private static TextBlock Heading(string text)
    {
        var heading = CenterText(text, size: 15, weight: FontWeights.Bold);
        heading.LineHeight = 19;
        heading.LineStackingStrategy = LineStackingStrategy.BlockLineHeight;
        AutomationProperties.SetHeadingLevel(heading, AutomationHeadingLevel.Level2);
        return heading;
    }

    private static TextBlock Glyph(string glyph, double size, string color)
    {
        var icon = new TextBlock
        {
            Text = glyph, FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"),
            FontSize = size, HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        icon.SetResourceReference(TextBlock.ForegroundProperty, color);
        return icon;
    }

    private static FrameworkElement DocumentMark(bool isDrop)
    {
        var drawing = new Canvas
        {
            Width = isDrop ? 42 : 34, Height = isDrop ? 60 : 44,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center, IsHitTestVisible = false,
        };
        var document = new System.Windows.Shapes.Path
        {
            Data = Geometry.Parse(isDrop
                ? "M 3,11 Q 3,4 10,4 L 20,4 L 20,21 Q 20,25 24,25 L 40,25 L 40,44 Q 40,51 33,51 L 10,51 Q 3,51 3,44 Z M 23,4 L 40,22 L 24,22 Q 23,22 23,21 Z"
                : "M 4,10 Q 4,4 10,4 L 27,4 Q 33,4 33,10 L 33,34 Q 33,40 27,40 L 10,40 Q 4,40 4,34 Z"),
        };
        document.SetResourceReference(System.Windows.Shapes.Shape.FillProperty, Appearance.AccentKey);
        drawing.Children.Add(document);
        var detail = new System.Windows.Shapes.Path
        {
            StrokeThickness = isDrop ? 3.8 : 2.0,
            StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round,
            Data = Geometry.Parse(isDrop ? "M 21.5,30 L 21.5,45 M 15.5,39 L 21.5,45 L 27.5,39"
                : "M 10,20 L 13.5,12 L 17,20 M 11.4,17 L 15.6,17 M 21,14 L 28,14 M 21,18 L 28,18"),
        };
        detail.SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, Appearance.IconDetailKey);
        drawing.Children.Add(detail);
        if (!isDrop)
        {
            var landscape = new System.Windows.Shapes.Path
            {
                Data = Geometry.Parse("M 10,24 L 27,24 Q 28,24 28,26 L 28,33 L 23,28 L 19,31 L 15,28 L 10,33 Z"),
            };
            landscape.SetResourceReference(System.Windows.Shapes.Shape.FillProperty, Appearance.IconDetailKey);
            drawing.Children.Add(landscape);
        }
        return drawing;
    }

    private static FrameworkElement ResultMark(bool success)
    {
        var drawing = new Canvas { Width = 48, Height = 54, HorizontalAlignment = HorizontalAlignment.Center,
            IsHitTestVisible = false };
        System.Windows.Shapes.Shape face = success
            ? new System.Windows.Shapes.Ellipse { Width = 48, Height = 48 }
            : new System.Windows.Shapes.Path
            {
                Data = Geometry.Parse("M 15,1 L 33,1 L 47,15 L 47,33 L 33,47 L 15,47 L 1,33 L 1,15 Z"),
            };
        face.SetResourceReference(System.Windows.Shapes.Shape.FillProperty,
            success ? Appearance.SuccessKey : "PmtFailureMark");
        Canvas.SetTop(face, 3);
        drawing.Children.Add(face);
        var tick = new System.Windows.Shapes.Path
        {
            Data = Geometry.Parse(success ? "M 15,28 L 21.3,36 L 32.8,18" : "M 16,19 L 32,35 M 16,35 L 32,19"),
            StrokeThickness = 4, StrokeStartLineCap = PenLineCap.Round,
            StrokeEndLineCap = PenLineCap.Round, StrokeLineJoin = PenLineJoin.Round,
        };
        tick.SetResourceReference(System.Windows.Shapes.Shape.StrokeProperty, Appearance.IconDetailKey);
        drawing.Children.Add(tick);
        return drawing;
    }

    private static void MainActionRow(WrapPanel row, bool large = false)
    {
        foreach (var button in row.Children.OfType<Button>())
        {
            button.MinHeight = button.Height = large ? 29 : 21;
            button.FontSize = CompactFontSize;
            button.Padding = new Thickness(8, 0, 8, 0);
            button.Margin = new Thickness(large ? 6 : 4, 0, large ? 6 : 4, 0);
            button.SetResourceReference(StyleProperty, "PmtMainAction");
        }
    }

    internal static Button ActionButton(string caption, Action handler, string? id = null, string? help = null)
    {
        var button = new Button
        {
            Content = caption, MinHeight = 26, Padding = new Thickness(10, 2, 10, 2),
            ToolTip = help,
        };
        if (id != null)
            AutomationProperties.SetAutomationId(button, id);
        if (help != null)
        {
            AutomationProperties.SetHelpText(button, help);
            if (caption is "−" or "+" or "‹" or "›")
                AutomationProperties.SetName(button, help);
        }
        button.Click += (_, _) => handler();
        return button;
    }

    private static Button AsyncButton(string title, Func<Task> action, string? id = null, string? help = null)
    {
        var button = ActionButton(title, () => { }, id, help);
        button.Click += async (_, _) => await action();
        return button;
    }

    private static WrapPanel CenterRow(params UIElement[] elements)
    {
        var row = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Center };
        foreach (var element in elements)
        {
            if (element is FrameworkElement widget)
                widget.Margin = new Thickness(5, 2, 5, 2);
            row.Children.Add(element);
        }
        return row;
    }

    private static void AddSpaced(Panel panel, FrameworkElement child, double spacing = 12)
    {
        if (panel.Children.Count > 0)
            child.Margin = new Thickness(child.Margin.Left, child.Margin.Top + spacing, child.Margin.Right, child.Margin.Bottom);
        panel.Children.Add(child);
    }

    private static void Announce(TextBlock block, string text)
    {
        if (block.Text == text)
            return;
        block.Text = text;
        UIElementAutomationPeer.CreatePeerForElement(block)?.RaiseAutomationEvent(AutomationEvents.LiveRegionChanged);
    }

    private Window Dialog(string title, double width, double height, UIElement content)
    {
        var window = new Window
        {
            Owner = this, Title = title, Width = width, Height = height,
            MinWidth = Math.Min(width, 420), MinHeight = Math.Min(height, 260),
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            ShowInTaskbar = false, FontFamily = FontFamily, FontSize = FontSize, Content = content,
        };
        window.SetResourceReference(BackgroundProperty, Appearance.BackgroundKey);
        window.SetResourceReference(ForegroundProperty, "PmtText");
        window.SourceInitialized += (_, _) => Appearance.InitializeWindow(window);
        return window;
    }

    internal void ShowError(string message) =>
        MessageBox.Show(this, message, Title, MessageBoxButton.OK, MessageBoxImage.Error);
}
