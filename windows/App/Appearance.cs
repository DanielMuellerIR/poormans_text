using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using Microsoft.Win32;

namespace PoorMansText;

internal static class Appearance
{
    internal const string BackgroundKey = "PmtBackground";
    internal const string SecondaryKey = "PmtSecondary";
    internal const string MutedKey = "PmtMuted";
    internal const string AccentKey = "PmtAccent";
    internal const string SurfaceKey = "PmtSurface";
    internal const string OutlineKey = "PmtOutline";
    internal const string DropHighlightKey = "PmtDropHighlight";
    internal const string DropOutlineKey = "PmtDropOutline";
    internal const string SuccessKey = "PmtSuccess";
    internal const string WarningKey = "PmtWarning";
    internal const string ErrorKey = "PmtError";
    internal const string IconDetailKey = "PmtIconDetail";

    internal static void Apply(string preference)
    {
        var application = Application.Current;
        bool contrast = SystemParameters.HighContrast;
        bool dark = !contrast && (preference == "dark"
            || preference != "light" && Registry.GetValue(
                @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
                "AppsUseLightTheme", 1) is 0);
        IsDark = dark;
#pragma warning disable WPF0001
        application.ThemeMode = contrast || preference == "system" ? ThemeMode.System
            : dark ? ThemeMode.Dark : ThemeMode.Light;
#pragma warning restore WPF0001
        var resources = application.Resources;
        resources[BackgroundKey] = contrast ? SystemColors.WindowBrush : new LinearGradientBrush(
            Color(dark ? "#323232" : "#ececec"), Color(dark ? "#32363e" : "#e2e5ed"),
            new Point(.50, 0), new Point(1, 1));
        resources[SecondaryKey] = contrast ? SystemColors.WindowTextBrush : Brush(dark ? "#aaaaaa" : "#737577");
        resources[MutedKey] = contrast ? SystemColors.WindowTextBrush : Brush(dark ? "#abaaaf" : "#555760");
        // Die Referenzaufnahmen enthalten ein Bildschirmprofil. WPF erwartet
        // die nach sRGB umgerechneten Farben der Dokument- und Statussymbole.
        resources[AccentKey] = contrast ? SystemColors.HotTrackBrush : Brush("#007aff");
        resources[IconDetailKey] = contrast ? SystemColors.WindowBrush : Brush(dark ? "#363738" : "#e4e6e8");
        resources[SurfaceKey] = contrast ? SystemColors.WindowBrush : Brush(dark ? "#08ffffff" : "#08000000");
        resources[OutlineKey] = contrast ? SystemColors.WindowTextBrush : Brush(dark ? "#696b6c" : "#afb0b2");
        resources[DropHighlightKey] = contrast ? SystemColors.WindowBrush : Brush(dark ? "#2871afff" : "#211767ce");
        resources[DropOutlineKey] = resources[AccentKey];
        resources[SuccessKey] = contrast ? SystemColors.WindowTextBrush : Brush(dark ? "#31d158" : "#35c759");
        resources["PmtFailureMark"] = contrast ? SystemColors.WindowTextBrush : Brush(dark ? "#ff4245" : "#ff383c");
        resources[WarningKey] = contrast ? SystemColors.WindowTextBrush : Brush(dark ? "#ffb15c" : "#915000");
        resources[ErrorKey] = contrast ? SystemColors.WindowTextBrush : Brush(dark ? "#ff8181" : "#b7232a");
        resources["PmtText"] = contrast ? SystemColors.WindowTextBrush : Brush(dark ? "#ebebeb" : "#242424");
        resources["PmtScrollTrack"] = contrast ? SystemColors.ScrollBarBrush : Brush(dark ? "#3d3f41" : "#f9f9f9");
        resources["PmtScrollThumb"] = contrast ? SystemColors.ControlTextBrush : Brush(dark ? "#787a7a" : "#bdbdbd");
        resources["PmtButtonFace"] = contrast ? SystemColors.ControlBrush : Brush(dark ? "#626465" : "#ffffff");
        resources["PmtButtonBorder"] = contrast ? SystemColors.ControlTextBrush : Brush(dark ? "#737576" : "#c8cbcf");
        resources["PmtPickerMenu"] = contrast ? SystemColors.WindowBrush : Brush(dark ? "#323232" : "#ffffff");
        resources["PmtPickerFace"] = contrast ? SystemColors.ControlBrush : Brush(dark ? "#66686a" : "#ffffff");
        resources["PmtInputHint"] = contrast ? SystemColors.WindowTextBrush : Brush(dark ? "#a4a4a4" : "#747474");
    }

    internal static bool IsDark { get; private set; }

    // Die Referenzmaße beschreiben die nutzbare Fläche. Titelzeile und Rand
    // kommen je nach DPI und Windows-Design zur gewünschten Größe hinzu.
    internal static void InitializeWindow(Window window)
    {
        ApplyCaption(window);
        // Die Vorgaben sind ganzzahlige logische Maße. Beim Anlegen des
        // HWND kann WPF bereits auf physische Pixel aufgerundet haben.
        // Ohne Rückrechnung würde z. B. aus 810 bei 125 % zuerst 810,4.
        double width = Math.Round(window.Width), height = Math.Round(window.Height);
        double minWidth = window.MinWidth, minHeight = window.MinHeight;
        if (!double.IsFinite(width) || !double.IsFinite(height))
            return;
        window.Loaded += SizeClient;

        void SizeClient(object sender, RoutedEventArgs args)
        {
            window.Loaded -= SizeClient;
            SetClientSize(window, width, height, minWidth, minHeight);
        }
    }

    private static void SetClientSize(Window window, double width, double height, double minWidth, double minHeight)
    {
        var handle = new WindowInteropHelper(window).Handle;
        var dpi = GetDpiForWindow(handle);
        if (dpi == 0 || !GetWindowRect(handle, out var outer) || !GetClientRect(handle, out var client))
            return;
        double scale = dpi / 96d;
        int outerWidth = outer.Right - outer.Left, outerHeight = outer.Bottom - outer.Top;
        int frameWidth = outerWidth - (client.Right - client.Left), frameHeight = outerHeight - (client.Bottom - client.Top);
        int Pixels(double size) => (int)Math.Round(size * scale);
        var screen = new MonitorInfo { Size = Marshal.SizeOf<MonitorInfo>() };
        int targetWidth = Pixels(width) + frameWidth, targetHeight = Pixels(height) + frameHeight;
        int x = outer.Left + (outerWidth - targetWidth) / 2, y = outer.Top + (outerHeight - targetHeight) / 2;
        if (GetMonitorInfoW(MonitorFromWindow(handle, 2), ref screen))
        {
            targetWidth = Math.Min(targetWidth, screen.Work.Right - screen.Work.Left);
            targetHeight = Math.Min(targetHeight, screen.Work.Bottom - screen.Work.Top);
            x = Math.Clamp(x, screen.Work.Left, screen.Work.Right - targetWidth);
            y = Math.Clamp(y, screen.Work.Top, screen.Work.Bottom - targetHeight);
        }
        window.MinWidth = Math.Min(Pixels(minWidth) + frameWidth, targetWidth) / scale;
        window.MinHeight = Math.Min(Pixels(minHeight) + frameHeight, targetHeight) / scale;
        window.Width = targetWidth / scale;
        window.Height = targetHeight / scale;
        _ = SetWindowPos(handle, IntPtr.Zero, x, y, targetWidth, targetHeight, 0x0014);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeRect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    private struct MonitorInfo { public int Size; public NativeRect Screen, Work; public uint Flags; }
    [DllImport("user32.dll")] private static extern uint GetDpiForWindow(IntPtr handle);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr handle, out NativeRect rect);
    [DllImport("user32.dll")] private static extern bool GetClientRect(IntPtr handle, out NativeRect rect);
    [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr handle, IntPtr after,
        int x, int y, int width, int height, uint flags);
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromWindow(IntPtr handle, uint flags);
    [DllImport("user32.dll")] private static extern bool GetMonitorInfoW(IntPtr handle, ref MonitorInfo info);

    internal static void ApplyCaption(Window window)
    {
        var handle = new WindowInteropHelper(window).Handle;
        int dark = IsDark ? 1 : 0;
        if (handle != IntPtr.Zero)
            _ = SetWindowAttribute(handle, 20, ref dark, sizeof(int));
    }

    [DllImport("dwmapi.dll", EntryPoint = "DwmSetWindowAttribute")]
    private static extern int SetWindowAttribute(IntPtr handle, int attribute, ref int value, int size);

    private static Color Color(string value) => (Color)ColorConverter.ConvertFromString(value)!;
    private static SolidColorBrush Brush(string value) => new(Color(value));
}
