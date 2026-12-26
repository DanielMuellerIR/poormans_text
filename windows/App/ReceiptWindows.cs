using System.IO;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using Microsoft.Win32;

namespace PoorMansText;

internal static class DialogAppearance
{
    internal static Brush Background => Tone(236, 50, SystemColors.WindowBrush);
    internal static Brush Group => Tone(232, 53, SystemColors.WindowBrush);
    internal static Brush SelectionRow => Tone(229, 56, SystemColors.WindowBrush);
    internal static Brush Field => Tone(255, 60, SystemColors.WindowBrush);
    internal static Brush DocumentArea => Tone(255, 30, SystemColors.WindowBrush);
    internal static Brush Border => Tone(213, 70, SystemColors.WindowTextBrush);
    internal static Brush Splitter => Tone(213, 0, SystemColors.WindowTextBrush);
    internal static Brush Secondary => Tone(110, 178, SystemColors.WindowTextBrush);

    private static Brush Tone(byte light, byte dark, Brush contrast)
    {
        if (SystemParameters.HighContrast)
            return contrast;
        byte value = Appearance.IsDark ? dark : light;
        var brush = new SolidColorBrush(Color.FromRgb(value, value, value));
        brush.Freeze();
        return brush;
    }

    internal static Border Divider() => new() { Height = 1, Background = Border };

    internal static Button Compact(Button button)
    {
        button.SetResourceReference(FrameworkElement.StyleProperty, "PmtMainAction");
        button.MinHeight = button.Height = 21;
        button.Padding = new Thickness(7, 0, 7, 0);
        button.VerticalContentAlignment = VerticalAlignment.Center;
        return button;
    }
}

public sealed partial class MainWindow
{
    partial void AddReceiptTools(WrapPanel panel)
    {
        panel.Children.Add(ActionButton(T("Extract Receipt Data…", "Belegdaten auslesen…"), ChooseReceipt,
            "chooseReceipt", T("Opens a PDF and builds an extraction mask.", "Öffnet ein PDF und erstellt eine Extraktionsmaske.")));
        panel.Children.Add(ActionButton(T("Apply Mask…", "Maske anwenden…"), () => new ReceiptBatchWindow(this).Show(),
            "receiptBatch", T("Uses one extraction mask for multiple PDF receipts.", "Verwendet eine Extraktionsmaske für mehrere PDF-Belege.")));
        foreach (var control in panel.Children.OfType<Control>())
            control.Margin = new Thickness(5, 2, 5, 2);
    }

    private void ChooseReceipt()
    {
        var picker = new OpenFileDialog { Filter = "PDF|*.pdf", Title = T("Choose Receipt PDF", "Beleg-PDF auswählen") };
        if (picker.ShowDialog(this) == true)
            new ReceiptEditorWindow(this, picker.FileName).Show();
    }
}

internal abstract class ReceiptWindow : Window
{
    protected readonly MainWindow Main;
    protected readonly ReceiptClient Client;

    protected ReceiptWindow(MainWindow main)
    {
        Main = main;
        Client = new ReceiptClient(main.Cli);
        Owner = main;
        ShowInTaskbar = false;
        FontFamily = main.FontFamily;
        FontSize = main.FontSize;
        WindowStartupLocation = WindowStartupLocation.CenterOwner;
        Background = DialogAppearance.Background;
        SetResourceReference(ForegroundProperty, "PmtText");
        SourceInitialized += (_, _) => Appearance.InitializeWindow(this);
    }

    protected string T(string en, string de) => Main.T(en, de);

    protected static StackPanel Row(params UIElement[] controls)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal };
        foreach (var control in controls)
        {
            if (control is FrameworkElement element && row.Children.Count > 0)
                element.Margin = new Thickness(6, 0, 0, 0);
            row.Children.Add(control);
        }
        return row;
    }

    protected static WrapPanel Wrap(params UIElement[] controls)
    {
        var row = new WrapPanel();
        foreach (var control in controls)
        {
            if (control is FrameworkElement element)
                element.Margin = new Thickness(0, 2, 6, 2);
            row.Children.Add(control);
        }
        return row;
    }

    protected static void Add(Panel panel, FrameworkElement child, double spacing = 8)
    {
        if (panel.Children.Count > 0)
            child.Margin = new Thickness(child.Margin.Left, child.Margin.Top + spacing, child.Margin.Right, child.Margin.Bottom);
        panel.Children.Add(child);
    }

    protected static Button Button(string label, Action action, string? id = null, string? help = null)
        => DialogAppearance.Compact(MainWindow.ActionButton(label, action, id, help));

    protected static Button AsyncButton(string label, Func<Task> action, string? id = null, string? help = null)
    {
        var button = Button(label, () => { }, id, help);
        button.Click += async (_, _) => await action();
        return button;
    }

    protected static FrameworkElement Group(string title, UIElement child, bool fitWidth = false)
    {
        var group = new StackPanel();
        var heading = MainWindow.Text(title, size: 12, weight: FontWeights.Medium);
        heading.Margin = new Thickness(10, 0, 0, 3);
        AutomationProperties.SetHeadingLevel(heading, AutomationHeadingLevel.Level2);
        group.Children.Add(heading);
        group.Children.Add(new Border
        {
            Padding = new Thickness(4), Child = child, CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(1), BorderBrush = DialogAppearance.Border,
            Background = DialogAppearance.Group, HorizontalAlignment = fitWidth ? HorizontalAlignment.Left : HorizontalAlignment.Stretch,
        });
        return group;
    }

    protected static TextBox Entry(string text, string name, string? id = null)
    {
        var input = new TextBox { Text = text, MinHeight = 26 };
        AutomationProperties.SetName(input, name);
        if (id != null)
            AutomationProperties.SetAutomationId(input, id);
        return input;
    }

    protected static FrameworkElement Labeled(string title, Control control)
    {
        var grid = new Grid();
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(110) });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        var label = new Label
        {
            Content = title, VerticalAlignment = VerticalAlignment.Center, Target = control,
            Padding = new Thickness(0, 0, 6, 0),
        };
        AutomationProperties.SetLabeledBy(control, label);
        grid.Children.Add(label);
        Grid.SetColumn(control, 1);
        grid.Children.Add(control);
        return grid;
    }

    protected static TextBlock Text(string text, string? color = null, double size = 13)
    {
        var block = MainWindow.Text(text, color, size);
        if (color is Appearance.SecondaryKey or Appearance.MutedKey)
            block.Foreground = DialogAppearance.Secondary;
        return block;
    }

    protected static void Status(TextBlock status, string message)
    {
        status.Visibility = message.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        if (status.Text == message)
            return;
        status.Text = message;
        System.Windows.Automation.Peers.UIElementAutomationPeer.CreatePeerForElement(status)?.RaiseAutomationEvent(
            System.Windows.Automation.Peers.AutomationEvents.LiveRegionChanged);
    }

    protected Window Sheet(string title, double width, double height, UIElement content)
    {
        var window = new Window
        {
            Owner = this, Title = title, Width = width, Height = height, MinWidth = width - 80,
            MinHeight = height - 50, Content = content, ShowInTaskbar = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, FontFamily = FontFamily, FontSize = FontSize,
        };
        window.Background = DialogAppearance.Background;
        window.SetResourceReference(ForegroundProperty, "PmtText");
        window.SourceInitialized += (_, _) => Appearance.InitializeWindow(window);
        return window;
    }

    protected string? SavePath(string title, string name)
    {
        var picker = new SaveFileDialog { Filter = "JSON|*.json", Title = title, FileName = name,
            AddExtension = true, DefaultExt = ".json", OverwritePrompt = false };
        return picker.ShowDialog(this) == true ? picker.FileName : null;
    }

    protected static bool OperationError(Exception error) =>
        CliBridge.IsOperationError(error) || error is FormatException or NotSupportedException;

    protected void Error(string message) => MessageBox.Show(this, message, Title, MessageBoxButton.OK, MessageBoxImage.Error);

    protected static void Reveal(string path)
    {
        if (!Path.IsPathFullyQualified(path) || !File.Exists(path))
            return;
        string explorer = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe");
        var info = new System.Diagnostics.ProcessStartInfo { FileName = explorer, UseShellExecute = false };
        info.ArgumentList.Add("/select," + path);
        using var process = System.Diagnostics.Process.Start(info);
    }
}
