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
        var station = new Workstation(() => new HostProcess(installation.HostExecutable, Installation.HostEnvironment), installation.DataFolder, action => queue.TryEnqueue(() => action()))
        {
            HostExecutable = installation.HostExecutable
        };
        window = new MainWindow(station, new Preferences(installation.PreferencesFile));
        window.Activate();
        // Starting it again hides that it stopped; the log must not.
        station.Host.StateChanged += () =>
        {
            if (station.Host.State is Client.HostState.Restarting or Client.HostState.Failed) Log.Write($"host {station.Host.State} {station.Host.Failure?.Message}");
        };
        // A copy for trying things out leaves no trace in Windows' own settings.
        if (!installation.IsTrial)
        {
            var notifier = new Notifier(BringToFront);
            var isInFront = true;
            window.Activated += (_, change) => isInFront = change.WindowActivationState != WindowActivationState.Deactivated;
            window.Closed += (_, _) => notifier.Close();
            station.Host.Said += (what, with) =>
            {
                if (what == "notify" && !isInFront) notifier.Post(with.GetProperty("title").GetString() ?? "", with.GetProperty("body").GetString() ?? "");
            };
        }
        station.Host.Start();
    }

    public void BringToFront() => window?.DispatcherQueue.TryEnqueue(() => window.BringToFront());
}
