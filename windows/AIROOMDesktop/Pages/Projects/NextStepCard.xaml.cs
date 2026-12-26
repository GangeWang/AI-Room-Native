using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>What the owner does next, one card for every step of a project.</summary>
public sealed partial class NextStepCard : UserControl
{
    ProjectState state = null!;
    readonly KeyedChildren<Button> leads;
    readonly KeyedChildren<QuotaWaitCard> waits;
    string? summary;

    public NextStepCard()
    {
        InitializeComponent();
        waits = new KeyedChildren<QuotaWaitCard>(SummaryWaits, _ => new QuotaWaitCard(state));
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
        SummaryTitle.Text = T.Of("最後一步：整段工作總結", "Last step: the work summary");
        SummaryNotice.Text = T.Of("每一輪都已驗收，檔案也已寫進你的專案資料夾，只差負責人的總結。",
            "Every round is accepted and its files are in your project folder. Only the lead's summary is missing.");
        RetrySummary.Content = T.Of("再寫一次總結", "Write the summary again");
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
        Acceptance.Visibility = When(!project.LacksSummary && state.Result is not null);
        MissingSummary.Visibility = When(project.LacksSummary);
        if (project.LacksSummary)
        {
            SummaryWaits.Visibility = When(!state.IsRunning && state.Waits.Count > 0);
            waits.Show([.. state.Waits.Select(wait => wait.Agent)], (id, card) =>
                card.Show(state.Waits.First(wait => wait.Agent == id), state.Waits[0].Agent == id));
            RetrySummary.Visibility = When(project.CanContinue && state.Waits.Count == 0);
            RetrySummary.IsEnabled = state.CanRun && !state.IsBusy;
        }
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

    async void OnRetrySummary(object sender, RoutedEventArgs args) => await state.Do("resume");
    async void OnNewSegment(object sender, RoutedEventArgs args) => await state.Do("newSegment");

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;
}
