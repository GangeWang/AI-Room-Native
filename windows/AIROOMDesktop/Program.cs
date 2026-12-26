using System.Runtime.InteropServices;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;

namespace AIROOM.Desktop;

/// <summary>A start of its own, so that a failure leaves a line in the log instead of a silent crash.</summary>
internal static class Program
{
    [STAThread]
    static int Main(string[] args)
    {
        try
        {
            var installation = new Installation(args);
            Directory.CreateDirectory(installation.Home);
            Log.File = installation.LogFile;
            AppDomain.CurrentDomain.UnhandledException += (_, error) => Log.Write($"unhandled {error.ExceptionObject}");
            WinRT.ComWrappersSupport.InitializeComWrappers();
            // One window per data folder. A second start only brings the first one forward.
            var instance = AppInstance.FindOrRegisterForKey(installation.DataFolder.ToLowerInvariant());
            if (!instance.IsCurrent)
            {
                Task.Run(() => instance.RedirectActivationToAsync(AppInstance.GetCurrent().GetActivatedEventArgs()).AsTask()).Wait();
                return 0;
            }
            Application.Start(_ =>
            {
                SynchronizationContext.SetSynchronizationContext(new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
                var app = new App(installation);
                instance.Activated += (_, _) => app.BringToFront();
            });
            return 0;
        }
        catch (Exception error)
        {
            Log.Write($"fatal {error}");
            _ = MessageBoxW(0, error.Message, "AI Room", 0x10);
            return 1;
        }
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int MessageBoxW(nint window, string text, string caption, uint type);
}
