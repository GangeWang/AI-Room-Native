using System.Runtime.InteropServices;
using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;

namespace AIROOM.Desktop.Backend;

/// <summary>Windows notifications for what happens while the owner is elsewhere. A click brings the window back.</summary>
internal sealed class Notifier
{
    readonly bool works;

    public Notifier(Action clicked)
    {
        try
        {
            AppNotificationManager.Default.NotificationInvoked += (_, _) => clicked();
            AppNotificationManager.Default.Register();
            works = true;
        }
        catch (COMException error) { Log.Write($"notifications {error.Message}"); }
    }

    public void Post(string title, string body)
    {
        if (!works) return;
        try
        {
            AppNotificationManager.Default.Show(new AppNotificationBuilder()
                .AddText(title, new AppNotificationTextProperties { MaxLines = 1 }).AddText(body).BuildNotification());
        }
        // Turned off in Windows' settings, for one. Never a reason to stop anything.
        catch (COMException error) { Log.Write($"notification {error.Message}"); }
    }

    /// <summary>Before the program ends, or Windows would start it again for a click.</summary>
    public void Close() { if (works) AppNotificationManager.Default.Unregister(); }
}
