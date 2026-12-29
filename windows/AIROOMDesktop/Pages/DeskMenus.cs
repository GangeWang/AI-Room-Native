using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages;

/// <summary>The two menus of a desk's header. They are filled when they open, so a long list of topics costs nothing until then.</summary>
internal sealed class DeskMenus
{
    /// <summary>`DeskPage.TopicRow` in AIROOMHostKit.</summary>
    public sealed record TopicRow(Guid Id, string Title, DateTimeOffset UpdatedAt, bool IsArchived);

    readonly DeskPage page;

    public DeskMenus(DeskPage page, MenuFlyout folder, MenuFlyout topics)
    {
        this.page = page;
        folder.Opening += (_, _) => FillFolder(folder);
        topics.Opening += (_, _) => FillTopics(topics);
    }

    public static string AppLabel(string executor) => executor switch
    {
        "Codex" => T.Of("在 Codex App 開新工作階段", "New session in Codex App"),
        "Claude Code" => T.Of("在 Claude App 開新工作階段", "New session in Claude App"),
        "DeepSeek Harness" => T.Of("打開 DeepSeek Harness", "Open DeepSeek Harness"),
        "Antigravity" => T.Of("打開 Antigravity", "Open Antigravity"),
        "ZCode" => T.Of("打開 ZCode", "Open ZCode"),
        _ => T.Of("執行器不支援", "Unsupported program"),
    };

    void FillFolder(MenuFlyout menu)
    {
        menu.Items.Clear();
        var isPersonal = page.OpenTopic is not { WorkFolder.Length: > 0 };
        // Choosing the folder in use again would throw away the round that can be undone.
        menu.Items.Add(Item(T.Of("個人資料夾（直接修改）", "Personal folder (edited in place)"), isPersonal ? "\uE73E" : "\uE77B", () => _ = page.Tell("desk.setFolder"), !isPersonal));
        menu.Items.Add(Item(T.Of("選擇其他資料夾…（在任務副本裡修改）", "Choose another folder… (edited in a task copy)"), "\uE8F4", ChooseFolder));
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Item(T.Of("在檔案總管顯示目前工作資料夾", "Show working folder in File Explorer"), "\uE8B7", () => _ = page.ShowFolder()));
    }

    async void ChooseFolder()
    {
        if (MainWindow.Of(page) is not { } window || await SystemFiles.PickFolder(page.XamlRoot, window.Warn) is not { } folder) return;
        var path = SystemFiles.ToHost(folder);
        if (string.Equals(path, page.OpenTopic?.WorkFolder, StringComparison.OrdinalIgnoreCase)) return;
        await page.Tell("desk.setFolder", new { agent = page.MemberId, path });
    }

    void FillTopics(MenuFlyout menu)
    {
        menu.Items.Clear();
        menu.Items.Add(new MenuFlyoutItem { Text = T.Of("話題（舊話題已歸檔，可隨時翻回）", "Topics (archived topics can be reopened)"), IsEnabled = false });
        foreach (var topic in page.Topics)
        {
            var item = Item($"{topic.Title} · {topic.UpdatedAt.ToLocalTime():g}", topic.IsArchived ? "\uE7B8" : "\uE73E",
                () => _ = page.Ask("desk.openTopic", new { topic = topic.Id }), topic.IsArchived && page.CanEdit);
            if (!topic.IsArchived) AutomationProperties.SetName(item, T.Of($"目前話題：{item.Text}", $"Current topic: {item.Text}"));
            menu.Items.Add(item);
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(Item(T.Of("重新命名目前話題…", "Rename current topic…"), "\uE8AC", Rename, page.CanEdit));
        menu.Items.Add(Item(page.OpenTopic is { IsProposingMemories: true } ? T.Of("成員正在整理記憶提議…", "The member is preparing suggestions…")
                : T.Of("請成員從這個話題提議記憶", "Ask for memory suggestions from this topic"), "\uEA80",
            () => _ = page.Ask("desk.proposeMemories", new { topic = page.OpenTopic?.Id }), page.OpenTopic is { CanProposeMemories: true } && page.CanEdit));
    }

    async void Rename()
    {
        if (page.OpenTopic is not { } topic) return;
        var name = new TextBox { Text = topic.Title, PlaceholderText = T.Of("話題名稱", "Topic name"), MaxLength = 60 };
        AutomationProperties.SetName(name, T.Of("話題名稱", "Topic name"));
        name.Loaded += (_, _) => { name.Focus(FocusState.Programmatic); name.SelectAll(); };
        var dialog = new ContentDialog
        {
            Title = T.Of("重新命名話題", "Rename topic"), Content = name, PrimaryButtonText = T.Of("儲存", "Save"), CloseButtonText = T.Of("取消", "Cancel"),
            DefaultButton = ContentDialogButton.Primary,
        };
        if (await Dialogs.Show(dialog, page.XamlRoot) == ContentDialogResult.Primary) await page.Ask("desk.renameTopic", new { topic = topic.Id, title = name.Text });
    }

    static MenuFlyoutItem Item(string text, string glyph, Action action, bool isEnabled = true)
    {
        var item = new MenuFlyoutItem { Text = text, Icon = new FontIcon { Glyph = glyph }, IsEnabled = isEnabled };
        item.Click += (_, _) => action();
        return item;
    }
}
