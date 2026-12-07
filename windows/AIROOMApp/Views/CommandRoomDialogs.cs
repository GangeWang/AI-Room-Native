using AIROOMCore;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOMApp.Views;

internal static class CommandRoomDialogs
{
    public static async Task ApproveAsync(XamlRoot root, CommandRoomHistory room)
    {
        var saved = App.CommandWork.Room(room.Id) ?? throw new IOException("找不到指揮室。");
        var card = saved.Approvals.Select(CommandRoomProtocol.RuntimeRecord<CommandRoomApproval>)
            .FirstOrDefault(item => item.Decision is null && item.Reason != "remote");
        if (card is null) return;
        var budget = new NumberBox { Header = "新的預算次數（0 為無上限）", Minimum = 0, Maximum = int.MaxValue,
            Value = Math.Min(int.MaxValue, (long)saved.Budget.Used + 1) };
        var details = new StackPanel { Spacing = 8 };
        if (card.WindowsReview is { } review)
        {
            details.Children.Add(Label(review.Edit.Path + "\n" + (card.Message ?? "")));
            details.Children.Add(new TextBox { Header = "目前檔案", IsReadOnly = true, TextWrapping = TextWrapping.Wrap,
                Text = review.Before ?? "（新檔）", MaxHeight = 135, AcceptsReturn = true });
            details.Children.Add(new TextBox { Header = "提案內容", IsReadOnly = true, TextWrapping = TextWrapping.Wrap,
                Text = review.Edit.Content ?? "（刪除檔案）", MaxHeight = 135, AcceptsReturn = true });
        }
        else if (card.Reason == "budgetExhausted") details.Children.Add(budget);
        else throw new IOException("此核准項目只能查看紀錄。");
        var dialog = Dialog(root, card.Reason == "budgetExhausted" ? "調整預算" : "核對檔案提案",
            new ScrollViewer { Content = details, MaxHeight = 390 }, "核准");
        dialog.SecondaryButtonText = "拒絕提案";
        var answer = await dialog.ShowAsync();
        if (answer == ContentDialogResult.None) return;
        int? limit = card.Reason == "budgetExhausted" && double.IsFinite(budget.Value)
            && Math.Truncate(budget.Value) == budget.Value ? (int)budget.Value : null;
        await App.CommandWork.DecideAsync(room.Id, card.Id, answer == ContentDialogResult.Primary, limit);
    }

    public static async Task DeliverAsync(XamlRoot root, CommandRoomHistory room)
    {
        var review = await App.CommandWork.PreviewAsync(room.Id);
        var push = new CheckBox { Content = "推送到 GitHub", IsEnabled = review.GitHubRepo is not null };
        var open = new CheckBox { Content = "建立 Pull Request", IsEnabled = false };
        var retire = new CheckBox { Content = "將乾淨的工作區移到保留區", IsEnabled = review.Uncommitted.Length == 0 };
        var title = new TextBox { Header = "PR 標題", Text = room.Title, IsEnabled = false, MaxLength = 200 };
        var body = new TextBox { Header = "PR 說明", Text = room.Goal, IsEnabled = false, AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap, MaxHeight = 130, MaxLength = 30_000 };
        push.Checked += (_, _) => open.IsEnabled = true;
        push.Unchecked += (_, _) => { open.IsChecked = false; open.IsEnabled = false; };
        open.Checked += (_, _) => { title.IsEnabled = true; body.IsEnabled = true; };
        open.Unchecked += (_, _) => { title.IsEnabled = false; body.IsEnabled = false; };
        var log = CommandRoomProtocol.Text(review.Changes, 5500);
        var status = CommandRoomProtocol.Text(review.Uncommitted, 2200);
        var details = new StackPanel { Spacing = 8, Children =
        {
            Label($"{review.Branch}\n{review.Head}\n{review.GitHubRepo ?? "本機交付"}"),
            Label("最近提交與變更檔案\n" + log),
            Label(status.Length == 0 ? "目前沒有未提交的檔案。" : "將保留的未提交或忽略檔案\n" + status),
            push, open, title, body, retire,
        } };
        var dialog = Dialog(root, "確認交回分支", new ScrollViewer { Content = details, MaxHeight = 420 }, "交回");
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        await App.CommandWork.DeliverAsync(room.Id, review, push.IsChecked == true, open.IsChecked == true,
            title.Text.Trim(), body.Text.Trim(), retire.IsChecked == true);
    }

    public static async Task UpgradeAsync(XamlRoot root, CommandRoomHistory room)
    {
        var dialog = Dialog(root, "升級成專案",
            Label($"「{room.Title}」將沿用指揮室工作區與已啟用的參與成員，從專案討論開始。"), "升級");
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        await App.CommandWork.UpgradeAsync(room.Id);
        App.Window?.NavigateTo("projects");
    }

    static TextBlock Label(string text) => new() { Text = text, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
    static ContentDialog Dialog(XamlRoot root, string title, object content, string action) => new()
    {
        XamlRoot = root, Title = title, Content = content, PrimaryButtonText = action, CloseButtonText = "取消",
        DefaultButton = ContentDialogButton.Close,
    };
}
