using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shell;
using System.Windows.Threading;

namespace PoorMansText;

public sealed partial class MainWindow
{
    private const int CaptionButtonBounds = 5;
    private const int NonClientMouseLeave = 0x02a2;
    private readonly DockPanel windowLayout = new();
    private readonly Grid titleBar = new();
    private readonly Grid clientArea = new();
    private readonly WindowChrome titleBarChrome = new() { UseAeroCaptionButtons = true };

    private void InitializeTitleBar()
    {
        // DWM zeichnet die Fensterknöpfe im verlängerten Rahmen und übernimmt
        // ihre Treffbereiche einschließlich des Andockmenüs unter Windows 11.
        Background = Brushes.Transparent;
        WindowChrome.SetWindowChrome(this, titleBarChrome);
        DockPanel.SetDock(titleBar, Dock.Top);
        windowLayout.Children.Add(titleBar);
        root.Margin = new Thickness(22, 12, 22, 12);
        clientArea.SetResourceReference(Panel.BackgroundProperty, Appearance.BackgroundKey);
        clientArea.Children.Add(root);
        windowLayout.Children.Add(clientArea);
        Content = windowLayout;

        RefreshTitleBarMetrics();
        SourceInitialized += (_, _) => HwndSource.FromHwnd(new WindowInteropHelper(this).Handle)?.AddHook(TitleBarMessage);
        ContentRendered += (_, _) => RefreshTitleBarMetrics();
        StateChanged += (_, _) => RefreshTitleBarMetricsAfterLayout();
        DpiChanged += (_, _) => RefreshTitleBarMetricsAfterLayout();
    }

    private void RefreshTitleBarMetricsAfterLayout() =>
        _ = Dispatcher.InvokeAsync(RefreshTitleBarMetrics, DispatcherPriority.Loaded);

    private void RefreshTitleBarMetrics()
    {
        if (WindowState == WindowState.Minimized)
            return;

        var frame = SystemParameters.WindowResizeBorderThickness;
        double height = Math.Max(36, SystemParameters.WindowCaptionButtonHeight + 4);
        titleBarChrome.ResizeBorderThickness = frame;
        titleBarChrome.CaptionHeight = height;
        titleBarChrome.GlassFrameThickness = new Thickness(0, height + frame.Top, 0, 0);

        // Ein maximiertes HWND reicht um den unsichtbaren Größenrahmen über
        // den Arbeitsbereich hinaus. Der Inhalt bleibt innerhalb des Monitors.
        var inset = WindowState == WindowState.Maximized ? frame : default;
        windowLayout.Margin = inset;

        double captionInset = Math.Max(144, 3 * SystemParameters.WindowCaptionButtonWidth) + frame.Right;
        var hwnd = new WindowInteropHelper(this).Handle;
        if (hwnd != IntPtr.Zero && GetWindowRect(hwnd, out var window)
            && DwmGetWindowAttribute(hwnd, CaptionButtonBounds, out var buttons, Marshal.SizeOf<ChromeRect>()) == 0
            && buttons.Left > 0 && buttons.Right > buttons.Left && buttons.Right <= window.Right - window.Left)
        {
            captionInset = (window.Right - window.Left - buttons.Left) / VisualTreeHelper.GetDpi(this).DpiScaleX;
        }

        titleBar.Height = height;
        titleBar.Margin = new Thickness(22, frame.Top - inset.Top, Math.Max(0, captionInset - inset.Right) + 10, 0);
        if (applicationMenu != null)
            applicationMenu.Margin = new Thickness(0, 0, titleBar.Margin.Right, 0);
    }

    private void BuildTitleBar()
    {
        titleBar.Children.Clear();
        titleBar.ColumnDefinitions.Clear();
        titleBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        titleBar.ColumnDefinitions.Add(new ColumnDefinition());
        titleBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var brand = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        brand.Children.Add(new Viewbox
        {
            Child = DocumentMark(isDrop: false), Height = 23, Margin = new Thickness(0, 0, 7, 0),
            IsHitTestVisible = false,
        });
        var title = Text(Title, size: 14, weight: FontWeights.SemiBold);
        title.TextWrapping = TextWrapping.NoWrap;
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
        brand.Children.Add(title);
        titleBar.Children.Add(brand);

        var tabs = new StackPanel
        {
            Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 8, 0),
        };
        convertTab = ActionButton(T("Convert", "Umwandeln"), () => SwitchWorkspace(false), "convertWorkspace");
        receiptTab = ActionButton(T("Receipts", "Belege"), () => SwitchWorkspace(true), "receiptWorkspace");
        foreach (var button in new[] { convertTab, receiptTab })
        {
            PrepareTitleBarButton(button);
            button.Margin = new Thickness(2, 0, 2, 0);
            tabs.Children.Add(button);
        }
        Grid.SetColumn(tabs, 1);
        titleBar.Children.Add(tabs);

        var menuButton = ActionButton("⋯", () => ShowApplicationMenu(), "openApplicationMenu", MenuCaption());
        PrepareTitleBarButton(menuButton);
        AutomationProperties.SetName(menuButton, MenuCaption());
        Grid.SetColumn(menuButton, 2);
        titleBar.Children.Add(menuButton);

        if (applicationMenu != null)
            clientArea.Children.Remove(applicationMenu);
        applicationMenu = BuildMenu();
        applicationMenu.VerticalAlignment = VerticalAlignment.Top;
        applicationMenu.HorizontalAlignment = HorizontalAlignment.Right;
        applicationMenu.Visibility = Visibility.Collapsed;
        applicationMenu.Margin = new Thickness(0, 0, titleBar.Margin.Right, 0);
        AutomationProperties.SetAutomationId(applicationMenu, "applicationMenu");
        applicationMenu.AddHandler(MenuItem.SubmenuClosedEvent, new RoutedEventHandler((_, _) =>
            _ = Dispatcher.InvokeAsync(() =>
            {
                if (!applicationMenu.Items.OfType<MenuItem>().Any(item => item.IsSubmenuOpen))
                    HideApplicationMenu();
            })));
        // Das aufgeklappte Menü liegt unter der Leiste, damit es bei
        // Mindestbreite keine der beiden Aufgaben überdeckt.
        clientArea.Children.Add(applicationMenu);
        UpdateSystemMenuTitle();
    }

    private static void PrepareTitleBarButton(Button button)
    {
        button.VerticalAlignment = VerticalAlignment.Center;
        button.SetResourceReference(StyleProperty, "PmtMainAction");
        WindowChrome.SetIsHitTestVisibleInChrome(button, true);
    }

    private static IntPtr TitleBarMessage(IntPtr hwnd, int message, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        // WindowChrome leitet den Treffertest an DWM weiter. Auch beim
        // Verlassen muss DWM die Hervorhebung der Fensterknöpfe zurücksetzen.
        if (message != NonClientMouseLeave)
            return IntPtr.Zero;
        handled = DwmDefWindowProc(hwnd, message, wParam, lParam, out var result);
        return result;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ChromeRect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hwnd, out ChromeRect rect);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd, int attribute, out ChromeRect rect, int size);
    [DllImport("dwmapi.dll")] [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool DwmDefWindowProc(IntPtr hwnd, int message, IntPtr wParam, IntPtr lParam, out IntPtr result);
}
