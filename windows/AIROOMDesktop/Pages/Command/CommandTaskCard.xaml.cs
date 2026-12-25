using System.Text.Json;
using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>One task the commander handed out: who does it, what it is about, and the files it holds or committed.</summary>
internal sealed partial class CommandTaskCard : UserControl
{
    /// <summary>A longer instruction does not fit in three lines.</summary>
    const int ShortInstruction = 140;
    JsonElement shown;
    RoomTask? task;
    bool isExpanded;

    public CommandTaskCard()
    {
        InitializeComponent();
        ActualThemeChanged += (_, _) => Paint();
        // Three lines of a long instruction can be fewer words on a narrow card.
        Instruction.IsTextTrimmedChanged += (_, _) => ShowMore();
    }

    public void Show(JsonElement value, RoomPerson? member, ArtStore art, bool readAll)
    {
        if (task is not null && !readAll && value.Equals(shown)) return;
        (shown, task) = (value, HostView.Read<RoomTask>(value));
        MemberName.Text = member?.Name ?? task.Member;
        Avatar.Visibility = CommandLook.When(member?.Look is not null);
        if (member?.Look is { } look) Avatar.Set(art, look, 22, task.Status == "running");
        (State.Text, State.Tone) = CommandLook.Task(task.Status);
        AutomationProperties.SetName(Card, $"{MemberName.Text}，{State.Text}");
        Instruction.Text = task.Instruction;
        var (files, label) = task.Held.Count > 0 ? (task.Held, T.Of("持有的鎖", "Holding")) : (task.Expected, T.Of("預計改動", "Expects to change"));
        Files.Visibility = CommandLook.When(files.Count > 0);
        FilesText.Text = string.Join(T.Of("、", ", "), files);
        AutomationProperties.SetName(FilesText, T.Of($"{label}：{FilesText.Text}", $"{label}: {FilesText.Text}"));
        ToolTipService.SetToolTip(Files, label);
        Commits.Visibility = CommandLook.When(task.Commits.Count > 0);
        CommitsText.Text = string.Join(" ", task.Commits);
        AutomationProperties.SetName(CommitsText, T.Of($"已提交 {task.Commits.Count} 筆：{CommitsText.Text}", $"{task.Commits.Count} commits: {CommitsText.Text}"));
        Unclaimed.Visibility = CommandLook.When(task.Unclaimed.Count > 0);
        UnclaimedText.Text = T.Of("沒申請就改了：", "Changed without a claim: ") + string.Join(T.Of("、", ", "), task.Unclaimed);
        Result.Inlines.Clear();
        if (task.Result.Length > 0) Result.Inlines.Add(RichText.Render(task.Result));
        Paint();
        Arrange();
    }

    void Paint()
    {
        if (task is null) return;
        FilesIcon.Glyph = task.Held.Count > 0 ? "\uE72E" : "\uE8A5";
        FilesIcon.Foreground = StudioTheme.Brush(this, task.Held.Count > 0 ? "StudioVioletBrush" : "StudioMutedBrush");
    }

    void Arrange()
    {
        if (task is null) return;
        Instruction.MaxLines = isExpanded ? 0 : 3;
        FilesText.MaxLines = UnclaimedText.MaxLines = isExpanded ? 0 : 2;
        CommitsText.TextWrapping = isExpanded ? TextWrapping.Wrap : TextWrapping.NoWrap;
        ResultPart.Visibility = CommandLook.When(isExpanded && task.Result.Length > 0);
        MoreButton.Content = isExpanded ? T.Of("收起", "Less") : T.Of("看完整內容", "More");
        AutomationProperties.SetName(MoreButton, $"{MoreButton.Content}：{MemberName.Text}，{task.Instruction}");
        ShowMore();
    }

    void ShowMore() => MoreButton.Visibility = CommandLook.When(isExpanded || task is { Result.Length: > 0 } || task?.Instruction.Length > ShortInstruction || Instruction.IsTextTrimmed);

    void OnMore(object sender, RoutedEventArgs args)
    {
        isExpanded = !isExpanded;
        Arrange();
    }
}
