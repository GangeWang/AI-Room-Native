using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>One topic from its material to its conclusion. It keeps nothing but what is open and what
/// the owner has chosen; everything else comes with each <see cref="Show"/>.</summary>
public sealed partial class RoundtableTopicView : UserControl
{
    Workstation station = null!;
    RoundtableDetail topic = null!;
    Guid? shown;
    KeyedChildren<RoundtableSpeech> versions = null!, reviews = null!;
    IReadOnlyList<RoundtableProject> projects = [];
    string? findingsShown, conclusionShown;

    public RoundtableTopicView()
    {
        InitializeComponent();
        foreach (var head in new[] { MaterialHead, VersionsHead, ReviewsHead, FindingsHead }) head.Toggled += Fold;
    }

    public event Action? CompareAsked { add => Talk.CompareAsked += value; remove => Talk.CompareAsked -= value; }

    public void Start(Workstation workstation)
    {
        station = workstation;
        versions = new(Versions, _ => new RoundtableSpeech());
        reviews = new(Reviews, _ => new RoundtableSpeech());
        Talk.Start(workstation);
        StopButton.Content = T.Of("停止", "Stop");
        ContinueButton.Content = ContinueMissingButton.Content = T.Of("繼續準備", "Continue preparing");
        RevealButton.Content = T.Of("公開", "Reveal");
        MaterialHead.Text = T.Of("材料／要求", "Material");
        VersionsHead.Text = T.Of("各成員的版本", "Versions");
        ReviewsHead.Text = T.Of("互評", "Peer reviews");
        RecompileButton.Content = T.Of("重新整理問題清單", "Compile again");
        ContinueReviewButton.Content = T.Of("繼續互評與整理", "Continue review and compilation");
        SkipReviewsButton.Content = T.Of("略過未完成的互評", "Skip unfinished reviews");
        ConclusionTitle.Text = T.Of("結論", "Conclusion");
        ConfirmButton.Content = T.Of("確認結論", "Confirm conclusion");
        ConfirmedMark.Text = T.Of("已確認", "Confirmed");
        HandoffButton.Content = T.Of("帶回專案", "Hand over");
        Projects.PlaceholderText = T.Of("選擇專案", "Choose project");
        AutomationProperties.SetName(Projects, T.Of("帶回專案", "Hand to project"));
        HandoffNote.Text = T.Of("結論會作為該專案下一次寫方案的材料，只用一次；不會自動寫檔或開工。",
            "The conclusion becomes material for that project's next plan, once; nothing runs automatically.");
    }

    public void Show(RoundtableDetail detail, IReadOnlyList<RoundtableVersion> versionList, IReadOnlyList<RoundtableVersion> reviewList,
        IReadOnlyList<RoundtableSaid> said, IReadOnlyList<RoundtableProject> projectList, bool isRunning)
    {
        topic = detail;
        var isAnother = shown != topic.Id;
        if (isAnother)
        {
            shown = topic.Id;
            MaterialHead.IsOpen = VersionsHead.IsOpen = ReviewsHead.IsOpen = FindingsHead.IsOpen = false;
        }
        Eyebrow.Text = $"ROUNDTABLE · {topic.Kind}";
        TitleText.Text = topic.Title;
        DrawSteps();
        DrawMembers(isRunning);
        Counts.Text = T.Of($"已交 {topic.Completed}/{topic.Total} · 問題 {topic.FindingCount} 個 · 呼叫 {topic.Calls} 次",
            $"{topic.Completed}/{topic.Total} in · {topic.FindingCount} issues · {topic.Calls} calls");
        Ring.Visibility = StopButton.Visibility = When(isRunning);
        Ring.IsActive = isRunning;

        MaterialText.Text = topic.Material;
        AttachmentsText.Text = T.Of("附件：", "Attachments: ") + string.Join("、", topic.Attachments);
        AttachmentsText.Visibility = When(topic.Attachments.Count > 0);
        FolderText.Text = T.Of("工作資料夾（各自的副本）：", "Working folder (own copies): ") + topic.Folder.Replace('/', '\\');
        FolderText.Visibility = When(topic.Folder.Length > 0);

        Preparing.Visibility = When(topic.Status == "preparing");
        PreparingNotice.Text = isRunning
            ? T.Of("成員正在各自準備，公開前互相看不到。", "Members are preparing independently; nobody sees the others yet.")
            : T.Of("準備被中斷了，可以繼續讓還沒交的成員準備。", "Preparation stopped; continue with members who haven't submitted.");
        Button(ContinueButton, topic.Status == "preparing" ? topic.CanContinuePreparing : null);

        Prepared.Visibility = When(topic.Status == "prepared");
        PreparedTitle.Text = topic.IsMissingSome ? T.Of("已有成員交稿", "Some members have submitted") : T.Of("大家都交了", "Everyone has submitted");
        PreparedText.Text = topic.PeerReview
            ? T.Of("公開後每位成員只看別人的版本互評，再由匯總成員整理問題清單。", "After reveal, each member reviews the others' versions; then the lead compiles an issue list.")
            : T.Of("公開後由匯總成員整理問題清單，接著開始審議。", "After reveal, the lead compiles an issue list, then deliberation starts.");
        Button(ContinueMissingButton, topic.Status == "prepared" ? topic.CanContinuePreparing : null);
        Button(RevealButton, topic.CanReveal);

        Revealed.Visibility = When(topic.IsRevealed);
        Speeches(versions, versionList, adoptedMark: true);
        Speeches(reviews, reviewList, adoptedMark: false);
        ReviewsHead.Visibility = When(reviewList.Count > 0);
        FindingsHead.Text = T.Of($"問題清單（{topic.FindingCount} 個）", $"Issue list ({topic.FindingCount})");
        DrawFindings();

        ReviewingNotice.Visibility = When(topic.Status == "reviewing" && isRunning);
        ReviewingNotice.Text = T.Of("正在互評並整理問題清單，完成後會自動開始審議。", "Reviewing and compiling issues; deliberation starts automatically.");
        Reviewing.Visibility = When(topic.CanContinueReview is not null);
        Button(ContinueReviewButton, topic.CanContinueReview);
        Button(SkipReviewsButton, topic.CanSkipReviews);

        Talk.Visibility = When(topic.IsRevealed && topic.HasRoom);
        Talk.Show(topic, said);
        DrawConclusion(projectList, isAnother);
        Fold();
    }

    void Fold()
    {
        MaterialBody.Visibility = When(MaterialHead.IsOpen);
        Versions.Visibility = When(VersionsHead.IsOpen);
        Reviews.Visibility = When(ReviewsHead.IsOpen && ReviewsHead.Visibility == Visibility.Visible);
        FindingsBody.Visibility = When(FindingsHead.IsOpen);
        // The folder is only looked through once the owner opens the material.
        Withheld.Show(station, MaterialHead.IsOpen ? topic.Folder : "", canEdit: true);
    }

    void DrawSteps()
    {
        var at = Array.IndexOf(["preparing", "prepared", "reviewing", "discussing", "conclusion", "confirmed"], topic.Status);
        (string Name, bool IsReached)[] steps =
        [
            (T.Of("各自準備", "Prepare"), true), (T.Of("公開", "Reveal"), at >= 2), (T.Of("審議", "Deliberate"), at >= 3),
            (T.Of("結論", "Conclude"), at >= 4), (T.Of("確認", "Confirm"), at >= 5),
        ];
        Steps.Children.Clear();
        for (var index = 0; index < steps.Length; index++)
        {
            var (name, isReached) = steps[index];
            var badge = new StudioBadge { Text = name, Tone = isReached ? StudioTone.Amber : StudioTone.Neutral, Glyph = isReached ? "\uE73E" : "" };
            AutomationProperties.SetName(badge, isReached ? T.Of($"{name}，已到", $"{name}, reached") : T.Of($"{name}，未到", $"{name}, not yet"));
            var step = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { badge } };
            if (index < steps.Length - 1) step.Children.Add(new FontIcon { Glyph = "\uE76C", FontSize = 10 });
            Steps.Children.Add(step);
        }
    }

    void DrawMembers(bool isRunning)
    {
        Members.Children.Clear();
        foreach (var member in topic.Members)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Margin = new Thickness(0, 0, 10, 0) };
            if (member.Look is { } look)
            {
                var avatar = new StudioAvatar();
                avatar.Set(station.Art, look, 24, isRunning: isRunning && member.Succeeded is null);
                AutomationProperties.SetName(avatar, member.Name);
                ToolTipService.SetToolTip(avatar, member.Name);
                row.Children.Add(avatar);
            }
            var (words, tone, glyph) = member.Succeeded switch
            {
                true => (T.Of("已交", "In"), StudioTone.Moss, "\uE73E"),
                false => (T.Of("沒有完成", "Failed"), StudioTone.Warning, "\uE7BA"),
                _ => (T.Of("未交", "Not in"), StudioTone.Neutral, ""),
            };
            var badge = new StudioBadge { Text = words, Tone = tone, Glyph = glyph, VerticalAlignment = VerticalAlignment.Center };
            AutomationProperties.SetName(badge, $"{member.Name}，{words}");
            row.Children.Add(badge);
            if (member.IsLead) row.Children.Add(new StudioBadge { Text = T.Of("匯總", "Lead"), VerticalAlignment = VerticalAlignment.Center });
            Members.Children.Add(row);
        }
    }

    void Speeches(KeyedChildren<RoundtableSpeech> rows, IReadOnlyList<RoundtableVersion> list, bool adoptedMark)
    {
        var byAgent = list.ToDictionary(one => one.Agent);
        rows.Show([.. list.Select(one => one.Agent)], (agent, row) =>
        {
            var one = byAgent[agent];
            var mark = adoptedMark && one.IsAdopted
                ? new StudioBadge { Text = T.Of("已採用", "Adopted"), Tone = StudioTone.Moss, Glyph = "\uE73E", VerticalAlignment = VerticalAlignment.Center }
                : null;
            var body = one.Succeeded || !adoptedMark ? one.Text : T.Of("沒有完成：", "Not completed: ") + one.Text;
            row.Show((topic.Id, one), station.Art, one.Look, one.Name, body, mark);
        });
    }

    void DrawFindings()
    {
        var failed = topic.FindingsError is not null;
        Findings.Visibility = When(!failed);
        FindingsProblem.Visibility = RecompileButton.Visibility = When(failed);
        FindingsProblem.Text = T.Of("問題清單沒有整理完成：", "Issue list failed: ") + topic.FindingsError;
        RecompileButton.IsEnabled = topic.CanRecompile;
        var text = topic.Findings.Length > 0 ? topic.Findings : T.Of("整理中……", "Compiling…");
        if (text == findingsShown) return;
        findingsShown = text;
        Findings.Content = Body(text);
    }

    void DrawConclusion(IReadOnlyList<RoundtableProject> projectList, bool isAnother)
    {
        Conclusion.Visibility = When(topic.Status is "conclusion" or "confirmed");
        Button(ConfirmButton, topic.CanConfirm);
        ConfirmedMark.Visibility = When(topic.Status == "confirmed");
        AdoptedText.Visibility = When(topic.Adopted is not null);
        AdoptedText.Text = T.Of($"採用：{topic.Adopted} 的版本", $"Adopted: {topic.Adopted}'s version");
        if (topic.Conclusion != conclusionShown) ConclusionText.Content = Body(conclusionShown = topic.Conclusion);
        HandedText.Visibility = When(topic.HandedTo is not null);
        HandedText.Text = T.Of("已帶回專案：", "Handed to project: ") + topic.HandedTo;
        if (isAnother || !projectList.SequenceEqual(projects))
        {
            var chosen = isAnother ? null : (Projects.SelectedItem as RoundtableProject)?.Id;
            projects = projectList;
            Projects.ItemsSource = projects;
            Projects.SelectedItem = projects.FirstOrDefault(project => project.Id == chosen);
        }
        Handoff.Visibility = When(topic.Status == "confirmed" && topic.HandedTo is null && projects.Count > 0);
        HandoffButton.IsEnabled = topic.CanHandOff && Projects.SelectedItem is not null;
    }

    static TextBlock Body(string source)
    {
        var text = RichText.Block(source);
        text.Style = (Style)Application.Current.Resources["StudioBody"];
        text.IsTextSelectionEnabled = true;
        return text;
    }

    /// <summary>Null takes the button away.</summary>
    static void Button(Button button, bool? isLive)
    {
        button.Visibility = When(isLive is not null);
        button.IsEnabled = isLive == true;
    }

    static Visibility When(bool isShown) => isShown ? Visibility.Visible : Visibility.Collapsed;

    async void OnStop(object sender, RoutedEventArgs args) => await station.Do("roundtable.stop");
    async void OnPrepare(object sender, RoutedEventArgs args) => await station.Do("roundtable.prepare", new { topic = topic.Id });
    async void OnReveal(object sender, RoutedEventArgs args) => await station.Do("roundtable.reveal", new { topic = topic.Id, skipPendingReviews = false });
    async void OnSkipReviews(object sender, RoutedEventArgs args) => await station.Do("roundtable.reveal", new { topic = topic.Id, skipPendingReviews = true });
    async void OnRecompile(object sender, RoutedEventArgs args) => await station.Do("roundtable.recompile", new { topic = topic.Id });
    async void OnConfirm(object sender, RoutedEventArgs args) => await station.Do("roundtable.confirm", new { topic = topic.Id });
    void OnProject(object sender, SelectionChangedEventArgs args) => HandoffButton.IsEnabled = topic.CanHandOff && Projects.SelectedItem is not null;

    async void OnHandoff(object sender, RoutedEventArgs args)
    {
        if (Projects.SelectedItem is RoundtableProject project) await station.Do("roundtable.handoff", new { topic = topic.Id, project = project.Id });
    }
}
