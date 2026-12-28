using System.Windows;

namespace PoorMansText;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        string? activation = Environment.GetEnvironmentVariable("PMT_SETUP_READY");
        Environment.SetEnvironmentVariable("PMT_SETUP_READY", null);
        var window = new MainWindow();
        MainWindow = window;
        var inputs = e.Args.SkipWhile(value => value == "--").ToArray();
        async void Initialize(object? sender, EventArgs args)
        {
            window.ContentRendered -= Initialize;
            await window.InitializeAsync();
            if (window.HasWorkingCli && Guid.TryParseExact(activation, "N", out _))
            {
                try
                {
                    if (EventWaitHandle.TryOpenExisting(@"Local\PoorMansText-Ready-" + activation, out var startup))
                    {
                        using (startup)
                            startup.Set();
                    }
                }
                catch (UnauthorizedAccessException) { /* Die Bereinigung kann beim Neustart erneut anlaufen. */ }
            }
            if (inputs.Length > 0)
                await window.OpenInputsAsync(inputs);
            else
                await window.CheckUpdatesAsync(true);
        }
        window.ContentRendered += Initialize;
        window.Show();
    }
}
