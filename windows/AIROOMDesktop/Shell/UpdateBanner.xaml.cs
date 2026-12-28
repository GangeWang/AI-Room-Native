using AIROOM.Client;
using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Shell;

/// <summary>A newer version, as the host found it. `page` is on GitHub: the core drops any other.</summary>
public sealed record NewRelease(string Version, string Current, string Page)
{
    public async Task Open() => await global::Windows.System.Launcher.LaunchUriAsync(new Uri(Page));
}

/// <summary>The strip above every page while a newer version waits. Nothing is downloaded or
/// installed by itself.</summary>
public sealed partial class UpdateBanner : UserControl
{
    Workstation? station;
    HostView? view;

    public UpdateBanner() => InitializeComponent();

    public void Follow(Workstation station)
    {
        this.station = station;
        view = station.Host.Open("update");
        view.Changed += _ => Update();
    }

    /// <summary>Also after the language changed.</summary>
    public void Update()
    {
        var release = view?.Value<NewRelease>("release");
        Visibility = release is null ? Visibility.Collapsed : Visibility.Visible;
        if (release is null) return;
        Words.Text = T.Of($"有新版本 {release.Version}（目前 {release.Current}）。下載後解壓縮，取代原本的程式資料夾即可，資料會保留。",
            $"Version {release.Version} is available (you have {release.Current}). Unzip the download over the app's folder; your data stays.");
        DownloadButton.Content = T.Of("前往下載", "Download");
        SkipButton.Content = T.Of("略過這版", "Skip this version");
        AutomationProperties.SetName(LaterButton, T.Of("稍後再提醒", "Remind me later"));
        ToolTipService.SetToolTip(LaterButton, T.Of("稍後再提醒", "Remind me later"));
    }

    async void OnDownload(object sender, RoutedEventArgs args) { if (view?.Value<NewRelease>("release") is { } release) await release.Open(); }
    void OnSkip(object sender, RoutedEventArgs args) => _ = station?.Do("update.skip");
    void OnLater(object sender, RoutedEventArgs args) => _ = station?.Do("update.dismiss");
}
