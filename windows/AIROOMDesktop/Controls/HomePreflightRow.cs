using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>Whether a member's program can be used. `HomePage.Check` in AIROOMHostKit.</summary>
public sealed record HomeCheck(MemberLook Look, bool IsBusy, string Program, string State);

/// <summary>One line of the check before work: the member, the state in words, and what to do about it.</summary>
public sealed partial class HomePreflightRow : Grid
{
    readonly StudioAvatar avatar = new() { VerticalAlignment = VerticalAlignment.Center };
    readonly TextBlock name = new()
    {
        Style = (Style)Application.Current.Resources["StudioBodyStrong"], VerticalAlignment = VerticalAlignment.Center,
        TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis,
    };
    readonly StackPanel state = new() { Orientation = Orientation.Horizontal, Spacing = 8 };

    public event Action<string>? SignInRequested;
    public event Action<string>? CheckRequested;
    public event Action? SettingsRequested;

    public HomePreflightRow()
    {
        ColumnSpacing = 8;
        MinHeight = 28;
        ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star) });
        ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        SetColumn(name, 1);
        SetColumn(state, 2);
        Children.Add(avatar);
        Children.Add(name);
        Children.Add(state);
    }

    public void Set(ArtStore art, HomeCheck check)
    {
        avatar.Set(art, check.Look, 28, check.IsBusy);
        name.Text = check.Look.Name;
        state.Children.Clear();
        switch (check.State)
        {
            case "ready": Badge(T.Of("已就緒", "Ready"), StudioTone.Moss, "\uE73E"); break;
            case "unreadable":
                Badge(T.Of("登入格式不支援", "Unsupported sign-in format"), StudioTone.Orange);
                Action(T.Of("查看設定", "View settings"), () => SettingsRequested?.Invoke());
                break;
            case "signIn":
                Badge(T.Of("需要登入", "Sign-in needed"), StudioTone.Orange);
                Action(T.Of("去登入", "Sign in"), () => SignInRequested?.Invoke(check.Program));
                Again(check);
                break;
            case "unsupported": Badge(T.Of("此平台不支援", "Unsupported platform"), StudioTone.Neutral); break;
            case "missing":
                Badge(T.Of("缺少程式", "CLI missing"), StudioTone.Danger);
                Action(T.Of("設定路徑", "Set path"), () => SettingsRequested?.Invoke());
                break;
            case "checking":
                state.Children.Add(new ProgressRing { Width = 14, Height = 14, MinWidth = 14, MinHeight = 14, IsActive = true });
                state.Children.Add(new TextBlock { Text = T.Of("檢查中", "Checking"), Style = (Style)Application.Current.Resources["StudioCaption"], VerticalAlignment = VerticalAlignment.Center });
                break;
            default:
                Badge(T.Of("無法確認", "Unconfirmed"), StudioTone.Neutral);
                Again(check);
                break;
        }
    }

    void Badge(string text, StudioTone tone, string glyph = "") =>
        state.Children.Add(new StudioBadge { Text = text, Tone = tone, Glyph = glyph, VerticalAlignment = VerticalAlignment.Center });

    void Action(string words, Action run)
    {
        var button = new Button { Content = words, Style = (Style)Application.Current.Resources["StudioSmallButton"] };
        AutomationProperties.SetName(button, $"{words}：{name.Text}");
        button.Click += (_, _) => run();
        state.Children.Add(button);
    }

    void Again(HomeCheck check)
    {
        var words = T.Of("重新檢查", "Check again");
        var button = new Button { Content = new FontIcon { Glyph = "\uE72C", FontSize = 12 }, Style = (Style)Application.Current.Resources["StudioSmallButton"] };
        ToolTipService.SetToolTip(button, words);
        AutomationProperties.SetName(button, $"{words}：{check.Look.Name}");
        button.Click += (_, _) => CheckRequested?.Invoke(check.Program);
        state.Children.Add(button);
    }
}
