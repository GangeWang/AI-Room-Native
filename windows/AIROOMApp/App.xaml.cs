using AIROOMApp.ViewModels;
using AIROOMCore;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppNotifications;

namespace AIROOMApp;

public partial class App : Application
{
    public static WorkbenchModel Model { get; private set; } = null!;
    public static MainWindow? Window { get; private set; }
    internal static Services.CommandRoomCreation CommandRooms { get; private set; } = null!;
    internal static Services.CommandRoomWork CommandWork { get; private set; } = null!;

    public App()
    {
        Program.Log("App ctor begin");
        InitializeComponent();
        Program.Log("App ctor end");
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        Program.Log("OnLaunched begin");
        Model = new WorkbenchModel(DispatcherQueue.GetForCurrentThread());
        var storage = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "AIROOMNative", "command-rooms");
        var git = new CommandRoomGitProcess();
        var locations = new CommandRoomLocalCheckout(storage);
        var files = new CommandRoomFiles(locations, git);
        CommandRooms = new(Model, new CommandRoomSetup(new CommandRoomWorkspace(git), storage));
        CommandWork = new(Model, locations, files, new(locations, files, git, new CommandRoomGitHubPullRequests()));
        Model.PropertyChanged += (_, _) => CommandWork.ObserveArchive();
        CommandWork.RecoverInterruptedRooms();
        Program.Log("model ready");
        AppNotificationManager.Default.NotificationInvoked += (_, _) => BringToFront();
        AppNotificationManager.Default.Register();
        Program.Log("notifications registered");
        Model.NotificationRequested += (title, body) => Services.Notifier.Post(title, body);
        Window = new MainWindow();
        Program.Log("window created");
        Window.Activate();
        // The tray icon lives as long as the app does; its menu can stop every
        // running member or close the app, exactly like the 全部中止 footer.
        tray = new Services.TrayService();
        tray.StopAllRequested += () => DispatcherQueue.GetForCurrentThread().TryEnqueue(() =>
        {
            StopAll();
            Services.Notifier.Post("AIROOM", "已中止所有執行中的工作。");
        });
        tray.ExitRequested += () => DispatcherQueue.GetForCurrentThread().TryEnqueue(() =>
        {
            if (Window is { } window) _ = window.CloseWithObsCleanupAsync();
        });
        Program.Log("window activated");
    }

    Services.TrayService? tray;

    internal static void StopAll()
    {
        CommandRooms.Cancel();
        CommandWork.Cancel();
        Model.StopAll();
    }

    public static void BringToFront()
    {
        Window?.Activate();
    }
}
