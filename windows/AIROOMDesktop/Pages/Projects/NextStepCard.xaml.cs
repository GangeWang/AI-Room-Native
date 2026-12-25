using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>What the owner does next, one card for every step of a project.</summary>
public sealed partial class NextStepCard : UserControl
{
    ProjectState state = null!;
    readonly KeyedChildren<Button> leads;
    string? summary;

    public NextStepCard()
    {
        InitializeComponent();
        leads = new KeyedChildren<Button>(Leads, id =>
        {
            var button = new Button { Style = (Style)Application.Current.Resources["StudioButton"] };
            button.Click += async (_, _) => await state.Do("chooseLead", project => new { project, member = id });
            return button;
        });
    }

    public void Open(ProjectState state)
    {
        this.state = state;
        DiscussionTitle.Text = T.Of("下一步：說清楚要做什麼，然後選負責人起草方案", "Next: explain the work, then choose a lead to draft the plan");
        DiscussionText.Text = T.Of("在下方會議室聊需求；成員可以只讀查看專案檔案核實現狀，不會改檔案。", "Discuss below; members may read the project files but never change them.");
        CompletedTitle.Text = T.Of("整段工作總結", "Work summary");
        NewSegmentButton.Content = T.Of("開始新的一段工作", "Start a new segment of work");
        Plan.Open(state);
        Round.Open(state);
        Acceptance.Open(state);
    }

    public void Show()
    {
        if (state.Project is not { } project) return;
        IsEnabled = state.CanRun;
        Discussion.Visibility = When(project.Step is "discussion" or "leader");
        Plan.Visibility = When(state.Plan is not null);
        Round.Visibility = When(state.Round is not null);
        Acceptance.Visibility = When(state.Result is not null);
        Completed.Visibility = When(project.Step == "completed");
        leads.Show(project.Members, (id, button) =>
        {
            button.Content = T.Of($"請 {state.Name(id)} 當負責人，起草方案", $"Ask {state.Name(id)} to lead");
            button.IsEnabled = !state.IsBusy;
        });
        Plan.Show();
        Round.Show();
        Acceptance.Show();
        NewSegmentButton.IsEnabled = !state.IsBusy;
        if (state.Summary == summary) return;
        summary = state.Summary;
        SummaryText.Inlines.Clear();
        if (summary is not null) SummaryText.Inlines.Add(RichText.Render(summary));
    }

    async void OnNewSegment(object sender, RoutedEventArgs args) => await state.Do("newSegment");

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;
}
