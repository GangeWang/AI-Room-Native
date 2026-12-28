using System.ComponentModel;
using System.Diagnostics;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.System;

namespace AIROOM.Desktop.Pages.Settings;

/// <summary>One official program: whether it is there and signed in, and where it is. Signing in
/// happens in the program's own window; AI Room never sees it.</summary>
public sealed partial class ProgramCard : UserControl
{
    readonly Workstation station;
    readonly SavedText path;
    string program = "";

    public ProgramCard(Workstation station)
    {
        this.station = station;
        InitializeComponent();
        path = new SavedText(PathBox, value => station.Ask<string>("settings.setProgramPath", new { program, path = value }), isPath: true);
        BrowseButton.Content = T.Of("選取…", "Browse…");
        DesktopText.Text = T.Of("開啟官方桌面 App", "Open Official Desktop App");
        CheckText.Text = T.Of("檢查 CLI 登入", "Check CLI Login");
        LoginText.Text = T.Of("去登入", "Sign in");
    }

    public void Show(ProgramLook look, bool canEdit)
    {
        program = look.Name;
        Logo.Executor = look.Name;
        NameText.Text = look.Name;
        Details.Visibility = When(look.IsSupported);
        if (!look.IsSupported)
        {
            Badge.Text = T.Of("這一版 Windows 還不支援", "Not supported on Windows yet");
            ConnectionText.Text = look.Path.Length > 0 ? T.Of($"你設定過的位置會留著：{SavedText.Native(look.Path)}", $"The location you set is kept: {SavedText.Native(look.Path)}") : "";
            ConnectionText.Visibility = When(look.Path.Length > 0);
            return;
        }
        ConnectionText.Text = look.Connection;
        NoteText.Text = look.Note;
        PathBox.PlaceholderText = T.Of($"自動尋找 {look.Command}", $"Automatically find {look.Command}");
        PathBox.IsEnabled = BrowseButton.IsEnabled = canEdit;
        path.Show(look.Path);
        var isChecking = look.Status == "checking";
        DesktopButton.Visibility = When(look.OpensDesktopApp);
        CheckButton.IsEnabled = !isChecking;
        Checking.Visibility = When(isChecking);
        LoginButton.Visibility = When(look.Status is "notLoggedIn" or "notConfirmed" or "timedOut");
        ShowStatus(look.Status, isChecking ? null : look.StatusWords);
        Label(PathBox, T.Of("程式位置", "Program location"));
        Label(BrowseButton, T.Of("選取程式位置", "Browse for the program"));
        Label(DesktopButton, DesktopText.Text);
        Label(CheckButton, CheckText.Text);
        Label(LoginButton, LoginText.Text);
    }

    void ShowStatus(string? status, string? words)
    {
        var (text, tone, glyph) = status switch
        {
            "authenticated" => (T.Of("已就緒", "Ready"), StudioTone.Moss, "\uE73E"),
            "unreadableSignIn" => (T.Of("登入格式不支援", "Unsupported sign-in format"), StudioTone.Orange, ""),
            "notLoggedIn" => (T.Of("需要登入", "Sign-in needed"), StudioTone.Orange, ""),
            "unsupportedPlatform" => (T.Of("此平台不支援", "Unsupported platform"), StudioTone.Neutral, ""),
            "missingExecutable" => (T.Of("找不到程式", "Not found"), StudioTone.Danger, ""),
            "checking" => (T.Of("檢查中", "Checking"), StudioTone.Neutral, ""),
            _ => (T.Of("未確認", "Unconfirmed"), StudioTone.Neutral, ""),
        };
        (Badge.Text, Badge.Tone, Badge.Glyph) = (text, tone, glyph);
        Badge.Visibility = When(status is not null);
        StatusRow.Visibility = When(words is not null);
        var isSignedIn = status == "authenticated";
        SignedInIcon.Visibility = SignedInText.Visibility = When(isSignedIn);
        InfoIcon.Visibility = InfoText.Visibility = When(!isSignedIn);
        (isSignedIn ? SignedInText : InfoText).Text = words ?? "";
    }

    /// <summary>Every card has the same buttons, so their names say which program they are for.</summary>
    void Label(UIElement element, string words) => AutomationProperties.SetName(element, T.Of($"{words}：{program}", $"{words}: {program}"));

    async void OnBrowse(object sender, RoutedEventArgs args)
    {
        if (await FilePickers.File(this, ".exe") is not { } chosen) return;
        if (await station.Ask<string>("settings.setProgramPath", new { program, path = chosen }) is { } kept) path.Show(kept);
    }

    void OnCheck(object sender, RoutedEventArgs args) => _ = station.Do("settings.checkProgram", new { program });

    async void OnLogin(object sender, RoutedEventArgs args)
    {
        if (await station.Ask<string>("settings.loginScript", new { program }) is not { Length: > 0 } script) return;
        // A console window of its own, where the official program asks for what it needs.
        try { using var _ = Process.Start(new ProcessStartInfo(SavedText.Native(script)) { UseShellExecute = true }); }
        catch (Win32Exception error) { station.Refuse(T.Of("登入視窗沒有打開：", "The sign-in window did not open: ") + error.Message); }
    }

    async void OnOpenDesktopApp(object sender, RoutedEventArgs args)
    {
        if (await station.Ask<string>("settings.desktopLink", new { program }) is not { Length: > 0 } link) return;
        var (app, uri) = (program == "Claude Code" ? "Claude" : program, new Uri(link));
        if (await Launcher.QueryUriSupportAsync(uri, LaunchQuerySupportType.Uri) != LaunchQuerySupportStatus.Available)
            station.Refuse(T.Of($"找不到 {app} 桌面 App，或其連結協定尚未註冊。", $"The official {app} desktop app is not installed or its link handler is unavailable."));
        else if (!await Launcher.LaunchUriAsync(uri))
            station.Refuse(T.Of("無法開啟官方桌面 App。", "Unable to open the official desktop app."));
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;
}
