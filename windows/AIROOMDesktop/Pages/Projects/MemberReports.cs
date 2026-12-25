using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>What each member did, in their own words, and a question to them.</summary>
public sealed partial class MemberReports : UserControl
{
    readonly KeyedChildren<MemberReport> cards;
    ProjectState state = null!;
    Guid? toOpen;

    public MemberReports()
    {
        IsTabStop = false;
        var list = new StackPanel { Spacing = 12 };
        cards = new KeyedChildren<MemberReport>(list, id => new MemberReport(state, id));
        Content = list;
    }

    public void Open(ProjectState state) => this.state = state;
    /// <summary>Shows this report as soon as it is known.</summary>
    public void OpenReport(Guid task) => toOpen = task;

    public void Show()
    {
        if (state.Project is not { } project) return;
        cards.Show(project.Members, (_, card) =>
        {
            card.Show();
            if (toOpen is { } task && card.OpenReport(task)) toOpen = null;
        });
    }
}

internal sealed partial class MemberReport : UserControl
{
    readonly ProjectState state;
    readonly string id;
    readonly StudioAvatar face = new();
    readonly TextBlock name = ProjectTexts.Of("StudioSectionTitle"), none = ProjectTexts.Caption(T.Of("還沒有分到任務。", "No tasks yet.")), answer = ProjectTexts.Of("StudioBody");
    readonly KeyedChildren<AskedText> reports;
    readonly TextBox question = new() { TextWrapping = TextWrapping.Wrap, MaxHeight = 110 };
    readonly Button ask = new() { Style = (Style)Application.Current.Resources["StudioButton"], VerticalAlignment = VerticalAlignment.Top };
    readonly Border answerPart;
    readonly ProjectDraft draft;
    ProjectMember? member;
    string? answered;

    public MemberReport(ProjectState state, string id)
    {
        (this.state, this.id) = (state, id);
        IsTabStop = false;
        name.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetHeadingLevel(name, AutomationHeadingLevel.Level2);
        answer.IsTextSelectionEnabled = true;
        var list = new StackPanel { Spacing = 4 };
        reports = new KeyedChildren<AskedText>(list, _ => new AskedText { Nothing = T.Of("（還沒有匯報）", "(no report yet)") });
        question.PlaceholderText = T.Of("問 TA 做了什麼（只讀回答，不改檔案）", "Ask about their work (read-only)");
        ask.Content = T.Of("提問", "Ask");
        draft = new ProjectDraft(question, "question " + id);
        draft.Changed += Allow;
        ask.Click += (_, _) => Ask();
        Grid.SetColumn(ask, 1);
        answerPart = new Border { Style = (Style)Application.Current.Resources["StudioWell"], Child = answer, Visibility = Visibility.Collapsed };
        Content = new Border
        {
            Style = (Style)Application.Current.Resources["StudioPanel"],
            Child = new StackPanel
            {
                Spacing = 10,
                Children =
                {
                    new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Children = { face, name } }, none, list,
                    new Grid { ColumnSpacing = 8, ColumnDefinitions = { new(), new() { Width = GridLength.Auto } }, Children = { question, ask } }, answerPart,
                },
            },
        };
    }

    public void Show()
    {
        if (state.Project is not { } project) return;
        draft.Open(project.Id);
        if (state.Member(id) is { } known && known != member) face.Set(state.Station.Art, (member = known).Look, 28, known.IsBusy);
        name.Text = state.Name(id);
        AutomationProperties.SetName(question, T.Of($"問 {name.Text} 做了什麼", $"Ask {name.Text} about their work"));
        var mine = state.Tasks.Where(task => task.Member == id).ToDictionary(task => task.Id.ToString());
        none.Visibility = mine.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        // A status or a report that changed may mean another text.
        reports.Show([.. mine.Keys], (task, line) => line.Show($"{mine[task].Title} · {mine[task].Label}", (mine[task].Status, mine[task].HasReport, mine[task].Returns),
            () => state.Ask<string>("report", project => new { project, task = mine[task].Id })));
        Allow();
        var next = state.Answers.GetValueOrDefault(id);
        if (next == answered) return;
        answered = next;
        answerPart.Visibility = next is null ? Visibility.Collapsed : Visibility.Visible;
        answer.Inlines.Clear();
        if (next is not null) answer.Inlines.Add(RichText.Render(next));
    }

    /// <summary>False when the task is not this member's.</summary>
    public bool OpenReport(Guid task)
    {
        var isMine = state.Tasks.Any(known => known.Id == task && known.Member == id);
        if (isMine) reports.Show([.. state.Tasks.Where(known => known.Member == id).Select(known => known.Id.ToString())], (key, line) => { if (key == task.ToString()) line.Open(); });
        return isMine;
    }

    void Allow() => ask.IsEnabled = state.CanRun && !state.IsRunning && !draft.IsEmpty;

    async void Ask()
    {
        if (!ask.IsEnabled) return;
        if (await state.Do("ask", project => new { project, member = id, text = draft.Text })) draft.Clear();
    }
}
