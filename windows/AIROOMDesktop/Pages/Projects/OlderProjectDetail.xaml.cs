using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>One record of the earlier project page: its step, its task, and what came of it.</summary>
public sealed partial class OlderProjectDetail : UserControl
{
    readonly ProjectDraft draft;
    readonly SavedText task;
    readonly KeyedChildren<Button> leads;
    Workstation station = null!;
    OlderProject? project;
    OlderWorkflow? workflow;
    bool canRun, isRunning, isComposing;

    public OlderProjectDetail()
    {
        InitializeComponent();
        draft = new ProjectDraft(DiscussionBox, "older discussion");
        draft.Changed += Allow;
        DiscussionBox.TextCompositionStarted += (_, _) => { isComposing = true; Allow(); };
        DiscussionBox.TextCompositionEnded += (_, _) => { isComposing = false; Allow(); };
        task = new SavedText(TaskBox, async value => project is { } kept
            ? (await station.Ask<KeptText>("projects.older.setTask", new { project = kept.Id, text = value.Replace("\r\n", "\n").Replace('\r', '\n') }))?.Text.Replace('\n', '\r') : null);
        leads = new KeyedChildren<Button>(Leads, id =>
        {
            var button = new Button { Style = (Style)Application.Current.Resources["StudioButton"] };
            button.Click += async (_, _) => await Do("chooseLead", project => new { project, member = id });
            return button;
        });
    }

    public void Open(Workstation station)
    {
        this.station = station;
        DiscussionBox.PlaceholderText = T.Of("輸入想討論的需求…", "Describe what you’d like to discuss…");
        AutomationProperties.SetName(DiscussionBox, T.Of("討論需求", "Discussion draft"));
        DiscussButton.Content = T.Of("請 Claude 和 Codex 討論需求", "Ask Claude and Codex to discuss it");
        LeadText.Text = T.Of("討論足夠後選負責人：", "When the discussion is done, choose a lead:");
        RejectedText.Text = T.Of("上一輪被駁回，請重新檢查方案。", "The last round was rejected. Check the plan again.");
        TaskTitle.Text = T.Of("工作需求", "Task");
        AutomationProperties.SetName(TaskBox, TaskTitle.Text);
        RunButton.Content = T.Of("在獨立副本執行（Codex）", "Run in Working Copy (Codex)");
        AcceptButton.Content = T.Of("確認套用到原資料夾", "Apply to Original Folder");
        ReviewButton.Content = T.Of("請 Claude 進行唯讀審查", "Request Claude Read-only Review");
        RejectButton.Content = T.Of("駁回這次修改", "Reject Changes");
        StopButton.Content = T.Of("中止", "Cancel");
        AutomationProperties.SetName(BusyRing, T.Of("正在工作", "Working"));
        WarningText.Text = T.Of("注意：這是工作副本與人工驗收機制，不是作業系統的沙箱。Codex CLI 仍以本機使用者權限啟動；不要用於不可信任的任務。",
            "Warning: This is a working-copy and human-review mechanism, NOT an OS sandbox. Codex runs with your account permissions. Do not use for untrusted tasks.");
        ReportTitle.Text = T.Of("執行報告", "Execution Report");
        NotesTitle.Text = T.Of("審查意見", "Review Notes");
    }

    public void Show(HostView view, OlderProject next)
    {
        var isAnother = next.Id != project?.Id;
        (project, workflow) = (next, view.Value<OlderWorkflow>("workflow"));
        (canRun, isRunning) = (view.Value<bool>("canRun"), view.Value<bool>("isRunning"));
        draft.Open(next.Id);
        TitleText.Text = next.Title;
        (Phase.Text, Phase.Tone) = (next.PhaseName, next.Phase switch
        {
            "executing" => StudioTone.Violet, "reviewing" => StudioTone.Orange, "accepted" => StudioTone.Moss, "rejected" or "failed" => StudioTone.Danger, _ => StudioTone.Neutral,
        });
        Facts.Show([(T.Of("原始路徑", "Original Path"), SavedText.Native(next.Folder))]);
        Steps.Visibility = WorkflowPart.Visibility = When(workflow is not null);
        if (workflow is not null) ShowStep(view.Value<List<string>>("steps") ?? [], workflow);
        TaskBox.IsReadOnly = !next.CanEditTask;
        if (isAnother || TaskBox.FocusState == FocusState.Unfocused) task.Show(next.Task.Replace('\n', '\r'));

        RunButton.Visibility = When(workflow is null && next.Phase is "draft" or "rejected" or "failed");
        AcceptButton.Visibility = ReviewButton.Visibility = RejectButton.Visibility = When(next.Phase == "reviewing");
        StopButton.Visibility = When(next.Phase == "executing" || isRunning && next.Phase == "reviewing");
        BusyRing.Visibility = When(isRunning);
        ShowResult(next);
        Allow();
    }

    void ShowStep(IReadOnlyList<string> steps, OlderWorkflow flow)
    {
        Steps.Show(steps, flow.StepIndex);
        StepText.Text = T.Of("目前階段：", "Current step: ") + steps.ElementAtOrDefault(flow.StepIndex);
        NoteText.Text = flow.Step switch
        {
            "leader" => T.Of("負責人：", "Lead: ") + (flow.Leader ?? T.Of("未選擇", "not chosen")),
            "proposal" => T.Of("工作方案（請確認後才允許執行）", "Plan (nothing runs until you approve it)"),
            "execution" => T.Of("已核准方案；Codex 在獨立副本執行中。", "Plan approved. Codex is working in a separate copy."),
            "review" => T.Of("執行完畢；必須逐檔檢查，由你決定驗收或駁回。", "The run is finished. Check each file, then accept or reject it."),
            "completed" => T.Of("專案已驗收完成", "The project is accepted"),
            _ => "",
        };
        NoteText.Visibility = When(NoteText.Text.Length > 0);
        DiscussionPart.Visibility = When(flow.Step == "discussion");
        leads.Show([.. flow.Participants.Select(person => person.Id)], (id, button) => button.Content = flow.Participants.First(person => person.Id == id).Name);
        Discussion.Children.Clear();
        foreach (var line in flow.Discussion)
        {
            var body = ProjectTexts.Of("StudioBody", line.Body);
            body.IsTextSelectionEnabled = true;
            Discussion.Children.Add(new Border
            {
                Style = (Style)Application.Current.Resources["StudioWell"],
                Child = new StackPanel { Spacing = 4, Children = { ProjectTexts.Name(line.Name), body } },
            });
        }
        ProposalText.Text = flow.Proposal;
        ProposalText.Visibility = When(flow.Step == "proposal");
        RejectedText.Visibility = When(flow.Step == "proposal" && flow.WasRejected);
        NextButton.Content = flow.Step switch
        {
            "leader" => T.Of("由負責人擬定可驗收方案", "Ask the lead for a plan"),
            "proposal" => T.Of("核准方案並在副本執行", "Approve and run in a copy"),
            _ => T.Of("重新在副本執行本輪任務", "Run this round again in a copy"),
        };
        NextButton.Visibility = When(flow.Step is "leader" or "proposal" || flow.Step == "execution" && project?.Phase == "failed");
    }

    void ShowResult(OlderProject next)
    {
        var hasFiles = next.Phase is "reviewing" or "accepted" or "rejected";
        ResultPart.Visibility = When(next.Report.Length > 0 || next.Review.Length > 0 || hasFiles);
        ReportTitle.Visibility = ReportText.Visibility = When(next.Report.Length > 0);
        if (ReportText.Text != next.Report) ReportText.Text = next.Report;
        NotesTitle.Visibility = NotesText.Visibility = When(next.Review.Length > 0);
        if (NotesText.Text != next.Review) NotesText.Text = next.Review;
        FilesTitle.Visibility = FilesPart.Visibility = When(hasFiles);
        FilesTitle.Text = $"{T.Of("檔案變更", "File Changes")} ({next.Count})";
        Files.Children.Clear();
        foreach (var file in next.Files) Files.Children.Add(ChangeReview.Row(file, Compare));
        if (next.Count > next.Files.Count) Files.Children.Add(ProjectTexts.Caption($"　… +{next.Count - next.Files.Count}"));
    }

    void Allow()
    {
        var isFree = canRun && !isRunning;
        DiscussButton.IsEnabled = isFree && !isComposing && !draft.IsEmpty;
        NextButton.IsEnabled = RunButton.IsEnabled = AcceptButton.IsEnabled = ReviewButton.IsEnabled = RejectButton.IsEnabled = isFree;
        foreach (var button in Leads.Children.OfType<Button>()) button.IsEnabled = isFree;
    }

    Task<bool> Do(string call) => Do(call, project => new { project });
    Task<bool> Do(string call, Func<Guid, object> with) => project is { } known ? station.Do("projects.older." + call, with(known.Id)) : Task.FromResult(false);

    async void OnDiscuss(object sender, RoutedEventArgs args) { if (await Do("discuss", project => new { project, text = draft.Text })) draft.Clear(); }
    async void OnNext(object sender, RoutedEventArgs args) => await Do(workflow?.Step switch { "leader" => "plan", "proposal" => "approve", _ => "run" });
    async void OnRun(object sender, RoutedEventArgs args) => await Do("run");
    async void OnReview(object sender, RoutedEventArgs args) => await Do("review");
    async void OnReject(object sender, RoutedEventArgs args) => await Do("reject");
    async void OnStop(object sender, RoutedEventArgs args) => await station.Do("projects.older.stop");

    async void Compare(ChangedFile file)
    {
        if (project is { } known && await station.Ask<FileSides>("projects.older.preview", new { project = known.Id, path = file.Path }) is { } sides)
            await ChangeDialogs.ShowSides(XamlRoot, file.Path, sides.Before, sides.After);
    }

    async void OnAccept(object sender, RoutedEventArgs args)
    {
        if (project is not { } asked || await station.Ask<List<ChangedFile>>("projects.older.changes", new { project = asked.Id }) is not { } files) return;
        if (!await WriteQuestion.Ask(XamlRoot, T.Of("確認寫回原始專案？", "Apply Changes to Original Project?"), asked.Folder, files, T.Of("核准寫回", "Approve and Apply"))) return;
        await station.Do("projects.older.accept", new { project = asked.Id, files = files.Select(file => new { path = file.Path, kind = file.Kind }) });
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;
}
