using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>The tasks in three columns: to do, in progress, done.</summary>
public sealed partial class ProjectBoard : UserControl
{
    readonly (TextBlock Title, KeyedChildren<TaskCard> Cards)[] columns = new (TextBlock, KeyedChildren<TaskCard>)[3];
    ProjectState state = null!;

    public ProjectBoard()
    {
        IsTabStop = false;
        var board = new Grid { ColumnSpacing = 12 };
        for (var index = 0; index < columns.Length; index++)
        {
            var title = ProjectTexts.Of("StudioSectionTitle");
            AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level2);
            var cards = new StackPanel { Spacing = 8 };
            columns[index] = (title, new KeyedChildren<TaskCard>(cards, _ => new TaskCard(state)));
            var column = new StackPanel { Spacing = 8, Children = { title, cards } };
            Grid.SetColumn(column, index);
            board.ColumnDefinitions.Add(new ColumnDefinition());
            board.Children.Add(column);
        }
        Content = board;
    }

    public void Open(ProjectState state) => this.state = state;

    public void Show()
    {
        string[] titles = [T.Of("待開始", "To do"), T.Of("進行中", "In progress"), T.Of("已完成", "Done")];
        for (var index = 0; index < columns.Length; index++)
        {
            var tasks = state.Tasks.Where(task => task.Column == index).ToDictionary(task => task.Id.ToString());
            columns[index].Title.Text = $"{titles[index]}　{tasks.Count}";
            AutomationProperties.SetName(columns[index].Title, T.Of($"{titles[index]}，{tasks.Count} 項", $"{titles[index]}, {tasks.Count}"));
            columns[index].Cards.Show([.. tasks.Keys], (id, card) => card.Show(tasks[id]));
        }
    }
}

/// <summary>One task: who does it, how far it is, and what stands in its way.</summary>
internal sealed partial class TaskCard : UserControl
{
    readonly ProjectState state;
    readonly StudioAvatar face = new() { VerticalAlignment = VerticalAlignment.Top };
    readonly TextBlock title = ProjectTexts.Name(), status = ProjectTexts.Caption(), findings = ProjectTexts.Caption(), waivers = ProjectTexts.Caption();
    readonly AskedText review = new() { MaxTextHeight = 140, IsPlain = true };
    readonly StackPanel body = new() { Spacing = 4 };
    TextBlock? files;
    TaskCardInfo? shown;
    ProjectMember? member;

    public TaskCard(ProjectState state)
    {
        this.state = state;
        IsTabStop = false;
        (title.MaxLines, title.TextTrimming, title.VerticalAlignment) = (2, TextTrimming.CharacterEllipsis, VerticalAlignment.Center);
        (findings.MaxLines, findings.TextTrimming) = (3, TextTrimming.CharacterEllipsis);
        Grid.SetColumn(title, 1);
        foreach (var part in new FrameworkElement[]
                 { new Grid { ColumnSpacing = 8, ColumnDefinitions = { new() { Width = GridLength.Auto }, new() }, Children = { face, title } }, status, review, findings, waivers }) body.Children.Add(part);
        Content = new Border { Style = (Style)Application.Current.Resources["StudioWell"], Child = body };
        ActualThemeChanged += (_, _) => Paint();
        Loaded += (_, _) => Paint();
    }

    public void Show(TaskCardInfo task)
    {
        var next = state.Member(task.Member);
        if (next != member && next is not null) face.Set(state.Station.Art, next.Look, 20, showsStatus: false);
        member = next;
        if (task == shown) return;
        shown = task;
        title.Text = task.Title;
        status.Text = Status(task);
        AutomationProperties.SetName(this, $"{state.Name(task.Member)}：{task.Title}，{status.Text}");
        review.Visibility = When(task.HasReview);
        if (task.HasReview) review.Show(T.Of("複核詳情", "Review details"), task, () => state.Ask<string>("review", project => new { project, task = task.Id }));
        if (files is not null) body.Children.Remove(files);
        files = task.Files.Count > 0 ? ProjectTexts.Files(task.Files) : null;
        if (files is not null) body.Children.Insert(body.Children.IndexOf(findings), files);
        findings.Text = task.Findings;
        findings.Visibility = When(task.Findings.Length > 0);
        ToolTipService.SetToolTip(findings, task.Findings.Length > 0 ? task.Findings : null);
        waivers.Text = T.Of($"異議返還已用 {task.Waivers}/{state.MaxWaivers} 次", $"Dispute refunds {task.Waivers}/{state.MaxWaivers}");
        waivers.Visibility = When(task.Waivers > 0);
        Paint();
    }

    static string Status(TaskCardInfo task) => task.Status switch
    {
        "reviewing" when task.Reviewer is { } reviewer => T.Of($"{task.Label}（{reviewer}）", $"{task.Label} ({reviewer})"),
        "fixing" => T.Of($"依複核修正（第 {task.Returns} 次退回）", $"Fixing (return {task.Returns})"),
        "done" when task.Changes > 0 => T.Of($"{task.Label} · 改了 {task.Changes} 個檔案", $"{task.Label} · {task.Changes} files"),
        "failed" => T.Of("沒有完成：", "Failed: ") + task.Failure,
        "disputed" => task.IsLeadRuling ? T.Of("對複核有異議，負責人裁定中", "Disputed, the lead is ruling") : T.Of("對複核有異議，等你裁定", "Disputed, waiting for your ruling"),
        _ => task.Label,
    };

    void Paint() => status.Foreground = StudioTheme.Brush(this, shown?.Status is "failed" or "disputed" ? "StudioWarningTextBrush" : "StudioMutedBrush");

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;
}
