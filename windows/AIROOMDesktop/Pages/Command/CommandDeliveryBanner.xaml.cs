using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.System;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>What handing the branch back did, on top of the room from then on.</summary>
internal sealed partial class CommandDeliveryBanner : UserControl
{
    Uri? link;

    public CommandDeliveryBanner() => InitializeComponent();

    /// <summary>Windows could not open the link.</summary>
    public event Action<string>? Refused;

    public void Show(RoomDelivery delivery)
    {
        TitleText.Text = T.Of($"分支 {delivery.Branch} 已交回（{delivery.Head}）", $"{delivery.Branch} is handed back ({delivery.Head})");
        PushedText.Text = T.Of("已推送", "Pushed");
        Pushed.Visibility = CommandLook.When(delivery.IsPushed);
        link = Page(delivery.PullRequest) ?? Page(delivery.Compare);
        LinkButton.Content = Page(delivery.PullRequest) is not null ? T.Of("打開 PR", "Open the pull request") : T.Of("到 GitHub 開 PR", "Open a pull request on GitHub");
        ToolTipService.SetToolTip(LinkButton, link?.AbsoluteUri);
        LinkButton.Visibility = CommandLook.When(link is not null);
        RetiredText.Text = T.Of("WIP 區已移到資源回收筒", "The worktree is in the Recycle Bin");
        Retired.Visibility = CommandLook.When(delivery.IsRetired);
        Facts.Visibility = CommandLook.When(delivery.IsPushed || delivery.IsRetired || link is not null);
        Problems.Text = string.Join("\n", delivery.Problems);
        Problems.Visibility = CommandLook.When(delivery.Problems.Count > 0);
    }

    /// <summary>The address comes from a program; only a web page may be opened.</summary>
    static Uri? Page(string? text) => Uri.TryCreate(text, UriKind.Absolute, out var page) && page.Scheme == Uri.UriSchemeHttps ? page : null;

    async void OnLink(object sender, RoutedEventArgs args)
    {
        if (link is { } page && !await Launcher.LaunchUriAsync(page)) Refused?.Invoke(T.Of("無法開啟瀏覽器。", "The browser could not be opened."));
    }
}
