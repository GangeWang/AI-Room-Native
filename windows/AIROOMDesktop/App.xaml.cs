using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;

namespace AIROOM.Desktop;

public partial class App : Application
{
    readonly Installation installation;
    MainWindow? window;

    internal App(Installation installation)
    {
        this.installation = installation;
        InitializeComponent();
        UnhandledException += (_, args) => Log.Write($"unhandled {args.Exception}");
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        var queue = DispatcherQueue.GetForCurrentThread();
        var station = new Workstation(() => new HostProcess(installation.HostExecutable, Installation.HostEnvironment), installation.DataFolder, action => queue.TryEnqueue(() => action()));
        window = new MainWindow(station, new Preferences(installation.PreferencesFile));
        window.Activate();
        station.Host.Start();
    }

    public void BringToFront() => window?.DispatcherQueue.TryEnqueue(() => window.BringToFront());
}
