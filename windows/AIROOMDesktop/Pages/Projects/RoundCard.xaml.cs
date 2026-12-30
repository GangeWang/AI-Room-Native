using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>A round: before it starts, the owner's word; while it runs, how far it is and what holds
/// it up (members without quota, disputes, a task that failed).</summary>
public sealed partial class RoundCard : UserControl
{
    readonly ProjectDraft note;
    readonly KeyedChildren<QuotaWaitCard> waits;
    readonly KeyedChildren<DisputeCard> disputes;
    ProjectState state = null!;

    public RoundCard()
    {
        InitializeComponent();
        note = new ProjectDraft(NoteBox, "round note");
        waits = new KeyedChildren<QuotaWaitCard>(Waits, _ => new QuotaWaitCard(state));
        disputes = new KeyedChildren<DisputeCard>(Disputes, _ => new DisputeCard(state));
    }

    public void Open(ProjectState state)
    {
        this.state = state;
        PendingText.Text = T.Of("下一步：開始這一輪前，確認按原計劃開始還是要求修改方案。附言會交給這一輪的成員，並在檢查時核對。",
            "Next: start as planned or request plan changes. A note goes to this round's members.");
        NoteBox.PlaceholderText = T.Of("附言（可留空）", "Note (optional)");
        AutomationProperties.SetName(NoteBox, NoteBox.PlaceholderText);
        Revision.Open(state, note, Allow);
        StartButton.Content = T.Of("按原計劃開始", "Start as planned");
        ChangeButton.Content = T.Of("要求修改方案", "Request plan changes");
        ContinueButton.Content = T.Of("繼續（重新派這一輪未完成的任務）", "Continue (re-dispatch unfinished tasks)");
        PausedText.Text = T.Of("已暫停。按「繼續」接著派任務。", "Paused. Press Resume to continue.");
        Parallel.Open(state);
    }

    public void Show()
    {
        Revision.Show();
        if (state.Project is not { } project || state.Round is not { } round) return;
        note.Open(project.Id);
        TitleText.Text = T.Of($"第 {round.Number} 輪：{round.Title}", $"Round {round.Number}: {round.Title}");
        GoalText.Text = round.Goal;
        GoalText.Visibility = When(round.Goal.Length > 0);
        var isPending = round.IsPending && !state.IsRunning;
        (Pending.Visibility, Started.Visibility) = (When(isPending), When(!isPending));
        Allow();
        DoneText.Text = T.Of($"已完成 {round.Done}/{round.Total} 項任務", $"{round.Done}/{round.Total} tasks done");
        Parallel.Show();

        // One filled button at a time: the first thing that waits.
        var isFirst = true;
        Waits.Visibility = When(state.Waits.Count > 0);
        waits.Show([.. state.Waits.Select(wait => wait.Agent)], (id, card) => { card.Show(state.Waits.First(wait => wait.Agent == id), isFirst); isFirst = false; });
        Disputes.Visibility = When(state.Disputes.Count > 0);
        disputes.Show([.. state.Disputes.Select(task => task.Task.ToString())], (id, card) =>
        {
            var task = state.Disputes.First(task => task.Task.ToString() == id);
            card.Show(task, isFirst && task.Ruling is null);
            isFirst &= task.Ruling is not null;
        });

        var failed = state.Tasks.FirstOrDefault(task => task.Status == "failed");
        Failure.Visibility = When(failed is not null);
        PausedText.Visibility = When(failed is null && project.IsPaused && !state.IsRunning);
        if (failed is null) return;
        FailureText.Text = T.Of($"「{failed.Title}」沒有完成：{failed.Failure}", $"{failed.Title} failed: {failed.Failure}");
        ReviewText.Visibility = When(failed.HasReview);
        if (failed.HasReview) ReviewText.Show(T.Of("複核詳情", "Review details"), failed, () => state.Ask<string>("review", project => new { project, task = failed.Id }));
        ContinueButton.IsEnabled = project.CanContinue && !state.IsBusy;
        ContinueButton.Style = (Style)Application.Current.Resources[isFirst ? "StudioPrimaryButton" : "StudioButton"];
    }

    void Allow()
    {
        Revision.Update();
        StartButton.IsEnabled = Revision.Ready(note);
        ChangeButton.IsEnabled = Revision.Ready(note) && !note.IsEmpty;
    }

    void OnStart(object sender, RoutedEventArgs args) => Start();
    async void Start()
    {
        if (IsLoaded && StartButton.IsEnabled)
            await Revision.Submit(note, call => state.Station.Do("projects.startRound", call));
    }
    async void OnChange(object sender, RoutedEventArgs args)
    {
        if (IsLoaded && ChangeButton.IsEnabled && !note.IsEmpty)
            await Revision.Submit(note, call => state.Station.Do("projects.changePlan", call));
    }
    async void OnContinue(object sender, RoutedEventArgs args) => await RoundReopeningDialog.Resume(state, XamlRoot);

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;
}
