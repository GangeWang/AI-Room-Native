using System.ComponentModel;
using System.Diagnostics;
using Windows.System;

namespace AIROOM.Desktop.Backend;

/// <summary>Opens the official desktop app of a member's program. What is handed over was decided by the host:
/// a link with at most the work folder in it, or nothing but the app's name. Port of the Mac's VendorDesktop.</summary>
internal static class DesktopApps
{
    /// <summary>`desk.app` in AIROOMHostKit.</summary>
    public sealed record App(string? Link, string Name);

    /// <summary>What to tell the owner, or null when the app was asked to open.</summary>
    public static async Task<string?> Open(App app)
    {
        if (app.Link is not null)
        {
            var link = new Uri(app.Link);
            var name = link.Scheme == "claude" ? "Claude" : "Codex";
            if (await Launcher.QueryUriSupportAsync(link, LaunchQuerySupportType.Uri) != LaunchQuerySupportStatus.Available)
                return T.Of($"找不到 {name} 桌面 App，或其連結協定尚未註冊。", $"The official {name} desktop app is not installed or its link handler is unavailable.");
            return await Launcher.LaunchUriAsync(link) ? null : T.Of("無法開啟官方桌面 App。", "Unable to open the official desktop app.");
        }
        // These have no link for a new session. Their installers put them here for the current user.
        var program = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", app.Name, app.Name + ".exe");
        if (!File.Exists(program)) return T.Of($"找不到 {app.Name}。", $"{app.Name} was not found.");
        try
        {
            using var started = Process.Start(new ProcessStartInfo(program) { UseShellExecute = true });
            return null;
        }
        catch (Win32Exception) { return T.Of("無法開啟官方桌面 App。", "Unable to open the official desktop app."); }
    }
}
