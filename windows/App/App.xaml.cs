using System.Windows;

namespace PoorMansText;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        var window = new MainWindow();
        MainWindow = window;
        var inputs = e.Args.SkipWhile(value => value == "--").ToArray();
        async void Initialize(object? sender, EventArgs args)
        {
            window.ContentRendered -= Initialize;
            await window.InitializeAsync();
            if (inputs.Length > 0)
                await window.OpenInputsAsync(inputs);
            else
                await window.CheckUpdatesAsync(true);
        }
        window.ContentRendered += Initialize;
        window.Show();
    }
}
