using System.Runtime.InteropServices;
using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Settings;

/// <summary>工作台: the version and its updates, and how this window looks.</summary>
public sealed partial class WorkbenchTab : UserControl
{
    static readonly string[] Themes = ["system", "light", "dark"];

    Workstation station = null!;
    NewRelease? release;
    bool isShowing;

    public WorkbenchTab()
    {
        InitializeComponent();
        // The window, which keeps the choice, is only known once the tab is in it.
        Loaded += (_, _) => ShowTheme();
    }

    public void Open(Workstation station)
    {
        this.station = station;
        UpdateHeader.Title = T.Of("版本與更新", "Version & Updates");
        DailyText.Text = T.Of("每天檢查一次 GitHub 上有沒有新版本", "Check GitHub for a new version once a day");
        AutomationProperties.SetName(DailySwitch, DailyText.Text);
        (DailySwitch.OnContent, DailySwitch.OffContent) = (T.Of("開啟", "On"), T.Of("關閉", "Off"));
        CheckButton.Content = T.Of("立即檢查", "Check Now");
        DownloadButton.Content = T.Of("前往下載", "Download");
        UpdateNote.Text = T.Of("只讀取 GitHub 公開的最新版本資訊，不會傳送你的任何資料，也不會自動下載或安裝。",
            "Only reads GitHub's public latest-release record. Nothing about you is sent, and nothing is downloaded or installed automatically.");
        ThemeText.Text = T.Of("外觀模式", "Appearance");
        AutomationProperties.SetName(ThemeBox, ThemeText.Text);
        isShowing = true;
        ThemeBox.ItemsSource = new[] { T.Of("系統", "System"), T.Of("亮色", "Light"), T.Of("暗色", "Dark") };
        isShowing = false;
        var processor = RuntimeInformation.ProcessArchitecture == Architecture.Arm64 ? "ARM64" : "x64";
        Facts.Show(
        [
            (T.Of("介面", "Interface"), "WinUI 3"),
            (T.Of("架構", "Architecture"), T.Of($"原生 {processor} · 無 Electron", $"Native {processor} · No Electron")),
            (T.Of("最低版本", "Minimum Windows"), T.Of("Windows 10 版本 2004", "Windows 10, version 2004")),
            (T.Of("本機資料", "Local Storage"), SavedText.Native(station.Folder)),
        ]);
        Notice.Text = T.Of("這是 offAice 的獨立原生實作。和原版的逐項對照見 docs/FEATURE_PARITY.md。",
            "This is an independent native implementation. See docs/FEATURE_PARITY.md for a feature-by-feature comparison.");
    }

    public void Show(HostView view, Changes changes)
    {
        if (!changes.Any("version", "checksDaily", "isCheckingUpdates", "updateWords", "release", "canEdit")) return;
        var version = view.Value<string>("version");
        VersionText.Text = T.Of($"目前版本 {version}", $"Current version {version}");
        isShowing = true;
        DailySwitch.IsOn = view.Value<bool>("checksDaily");
        isShowing = false;
        DailySwitch.IsEnabled = view.Value<bool>("canEdit");
        var isChecking = view.Value<bool>("isCheckingUpdates");
        CheckButton.IsEnabled = !isChecking;
        Checking.Visibility = When(isChecking);
        StatusText.Text = view.Value<string>("updateWords") ?? "";
        release = view.Value<NewRelease>("release");
        DownloadButton.Visibility = When(release is not null);
    }

    void ShowTheme()
    {
        if (MainWindow.Of(this) is not { } window) return;
        isShowing = true;
        ThemeBox.SelectedIndex = Math.Max(0, Array.IndexOf(Themes, window.Preferences.Theme));
        isShowing = false;
    }

    void OnThemeChosen(object sender, SelectionChangedEventArgs args)
    {
        if (!isShowing && ThemeBox.SelectedIndex >= 0 && MainWindow.Of(this) is { } window) window.Preferences.Theme = Themes[ThemeBox.SelectedIndex];
    }

    async void OnDailyToggled(object sender, RoutedEventArgs args)
    {
        if (isShowing) return;
        var wanted = DailySwitch.IsOn;
        if (await station.Do("settings.setDailyCheck", new { value = wanted })) return;
        isShowing = true;
        DailySwitch.IsOn = !wanted;
        isShowing = false;
    }

    void OnCheck(object sender, RoutedEventArgs args) => _ = station.Do("update.check");
    async void OnDownload(object sender, RoutedEventArgs args) { if (release is { } found) await found.Open(); }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;
}
