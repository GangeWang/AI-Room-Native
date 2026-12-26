using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>The lead's plan: agree and start, or say what has to be different.</summary>
public sealed partial class PlanCard : UserControl
{
    readonly ProjectDraft note, opinion;
    ProjectState state = null!;
    ProjectPlan? shown;
    Guid opened;

    public PlanCard()
    {
        InitializeComponent();
        (note, opinion) = (new ProjectDraft(NoteBox, "plan note"), new ProjectDraft(OpinionBox, "plan opinion"));
        opinion.Changed += Allow;
    }

    public void Open(ProjectState state)
    {
        this.state = state;
        NoteBox.PlaceholderText = T.Of("給第一輪的附言（可留空）", "Note for the first round (optional)");
        AutomationProperties.SetName(NoteBox, NoteBox.PlaceholderText);
        ConfirmButton.Content = T.Of("確認方案，開工", "Confirm plan and start");
        OpinionBox.PlaceholderText = T.Of("要改一下：寫下要負責人改什麼", "Request changes to the plan");
        AutomationProperties.SetName(OpinionBox, OpinionBox.PlaceholderText);
        ChangeButton.Content = T.Of("要改一下", "Request changes");
        Parallel.Open(state);
    }

    public void Show()
    {
        if (state.Project is not { } project || state.Plan is not { } plan) return;
        if (project.Id != opened)
        {
            // The level is only a proposal until the owner starts.
            opened = project.Id;
            Level.Show(state.Levels, project.Level);
        }
        note.Open(project.Id);
        opinion.Open(project.Id);
        Parallel.Show();
        Allow();
        if (plan == shown) return;
        shown = plan;
        TitleText.Text = T.Of($"方案（第 {plan.Version} 版，負責人：{plan.Lead}）", $"Plan v{plan.Version}");
        var facts = new List<(string, string)> { (T.Of("目標", "Goal"), plan.Objective), (T.Of("範圍", "Scope"), plan.Scope) };
        if (plan.Deliverables.Count > 0) facts.Add((T.Of("交付", "Deliverables"), string.Join(T.Of("；", "; "), plan.Deliverables)));
        if (plan.Acceptance.Count > 0) facts.Add((T.Of("怎樣算完成", "Done when"), string.Join(T.Of("；", "; "), plan.Acceptance)));
        Facts.Show(facts);
        Rounds.Children.Clear();
        foreach (var round in plan.Rounds) Rounds.Children.Add(Row(round));
    }

    StackPanel Row(PlannedRound round)
    {
        var rows = new StackPanel { Spacing = 6, Children = { ProjectTexts.Of("StudioBodyStrong", $"{round.Title}{T.Of("：", ": ")}{round.Goal}") } };
        foreach (var task in round.Tasks)
        {
            var face = new StudioAvatar { VerticalAlignment = VerticalAlignment.Top };
            if (state.Member(task.Member) is { } member) face.Set(state.Station.Art, member.Look, 20, showsStatus: false);
            var title = ProjectTexts.Name(task.Title);
            (title.MaxWidth, title.VerticalAlignment, title.Margin) = (180, VerticalAlignment.Top, new Thickness(0, 2, 0, 0));
            var goal = ProjectTexts.Caption(task.Goal);
            (goal.MaxLines, goal.TextTrimming, goal.Margin) = (2, TextTrimming.CharacterEllipsis, new Thickness(0, 2, 0, 0));
            ToolTipService.SetToolTip(goal, task.Goal);
            var row = new Grid { ColumnSpacing = 8, ColumnDefinitions = { Auto(), Auto(), new(), Auto() }, Children = { face, title, goal } };
            Grid.SetColumn(title, 1);
            Grid.SetColumn(goal, 2);
            if (task.Files.Count > 0)
            {
                var files = ProjectTexts.Files(task.Files);
                (files.MaxWidth, files.VerticalAlignment, files.Margin) = (190, VerticalAlignment.Top, new Thickness(0, 2, 0, 0));
                Grid.SetColumn(files, 3);
                row.Children.Add(files);
            }
            AutomationProperties.SetName(row, $"{state.Name(task.Member)}：{task.Title}");
            rows.Children.Add(row);
        }
        return rows;

        static ColumnDefinition Auto() => new() { Width = GridLength.Auto };
    }

    void Allow()
    {
        ConfirmButton.IsEnabled = !state.IsBusy;
        ChangeButton.IsEnabled = !state.IsBusy && !opinion.IsEmpty;
    }

    void OnConfirm(object sender, RoutedEventArgs args) => Confirm();
    void OnChange(object sender, RoutedEventArgs args) => Change();

    async void Confirm()
    {
        if (ConfirmButton.IsEnabled) await note.Submit(text => state.Do("confirmPlan", project => new { project, level = Level.Chosen, note = text }));
    }

    async void Change()
    {
        if (ChangeButton.IsEnabled) await opinion.Submit(text => state.Do("changePlan", project => new { project, note = text }));
    }
}
