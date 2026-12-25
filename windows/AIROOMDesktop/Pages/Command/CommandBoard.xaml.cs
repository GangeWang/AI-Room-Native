using System.Text.Json;
using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>The task board: one card for each task, open work first, and what the owner decided before.</summary>
internal sealed partial class CommandBoard : UserControl
{
    readonly KeyedChildren<CommandTaskCard> open, finished;

    public CommandBoard()
    {
        InitializeComponent();
        open = new(OpenTasks, _ => new CommandTaskCard());
        finished = new(FinishedTasks, _ => new CommandTaskCard());
        EmptyTitle.Text = T.Of("還沒有任務", "No tasks yet");
        EmptyText.Text = T.Of("指揮官派工後，每個任務會在這裡出現一張卡。", "Each task the commander hands out shows up here as a card.");
    }

    public void ShowTasks(IReadOnlyList<KeyValuePair<string, JsonElement>> tasks, IReadOnlyDictionary<string, RoomPerson> people, ArtStore art, bool readAll)
    {
        var known = tasks.ToDictionary(task => task.Key, task => (task.Value, Task: HostView.Read<RoomTask>(task.Value)));
        string[] running = [.. known.Where(task => !task.Value.Task.IsFinished).Select(task => task.Key)], ended = [.. known.Keys.Except(running)];
        void Update(string id, CommandTaskCard card) => card.Show(known[id].Value, people.GetValueOrDefault(known[id].Task.Member), art, readAll);
        open.Show(running, Update);
        finished.Show(ended, Update);
        Head(OpenPart, OpenHeading, T.Of("進行中", "Open"), running.Length);
        Head(FinishedPart, FinishedHeading, T.Of("已結束", "Finished"), ended.Length);
        ShowEmpty();
    }

    public void ShowDecisions(IReadOnlyList<RoomDecision> decisions)
    {
        Decisions.Children.Clear();
        foreach (var decision in decisions) Decisions.Children.Add(Row(decision));
        Head(DecidedPart, DecidedHeading, T.Of("核准紀錄", "Approvals"), decisions.Count);
        ShowEmpty();
    }

    static void Head(FrameworkElement part, TextBlock heading, string title, int count)
    {
        part.Visibility = CommandLook.When(count > 0);
        heading.Text = $"{title}　{count}";
        AutomationProperties.SetName(heading, T.Of($"{title}，{count} 件", $"{title}, {count}"));
    }

    void ShowEmpty()
    {
        Empty.Visibility = CommandLook.When(new[] { OpenPart, FinishedPart, DecidedPart }.All(part => part.Visibility == Visibility.Collapsed));
        Scroller.Visibility = CommandLook.When(Empty.Visibility == Visibility.Collapsed);
    }

    static Border Row(RoomDecision decision)
    {
        var (text, tone) = CommandLook.Decision(decision.Decision);
        var badge = new StudioBadge { Text = text, Tone = tone, VerticalAlignment = VerticalAlignment.Top };
        Grid.SetColumn(badge, 1);
        var words = new StackPanel
        {
            Spacing = 2,
            Children = { new TextBlock { Text = decision.Title, Style = CommandLook.Style("StudioCaption"), MaxLines = 2, TextTrimming = TextTrimming.CharacterEllipsis, IsTextSelectionEnabled = true } },
        };
        ToolTipService.SetToolTip(words, decision.Title);
        if (decision.At is { } at) words.Children.Add(new TextBlock { Text = at.ToLocalTime().ToString("g"), Style = CommandLook.Style("StudioCaption") });
        var row = new Border
        {
            Style = CommandLook.Style("StudioWell"),
            Child = new Grid { ColumnSpacing = 8, ColumnDefinitions = { new(), new() { Width = GridLength.Auto } }, Children = { words, badge } },
        };
        AutomationProperties.SetName(row, $"{decision.Title}，{text}");
        return row;
    }
}
