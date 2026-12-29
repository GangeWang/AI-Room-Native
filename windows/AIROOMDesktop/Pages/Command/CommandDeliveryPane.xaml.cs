using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.System;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>Before the branch goes back: what it carries, where it goes and what happens to the room. Nothing
/// leaves the computer until the owner presses the button, and Enter alone never does. While it is being
/// handed back, leaving becomes stopping, and Escape does nothing so that it is not stopped by accident.</summary>
internal sealed partial class CommandDeliveryPane : UserControl
{
    sealed record Outcome(bool IsDelivered);

    readonly CommandCaller caller;
    readonly string room;
    RoomReview? review;
    bool canEdit;
    /// <summary>The review whose choices are in the boxes.</summary>
    int filled;
    bool isAsking;

    public CommandDeliveryPane(CommandCaller caller, string room, string name, bool cleanupOnly)
    {
        InitializeComponent();
        (this.caller, this.room) = (caller, room);
        // While the preview loads (or if it fails) there is no plan yet.
        ShowAction(cleanupOnly);
        RoomName.Text = name;
        AgainButton.Content = T.Of("重新查看", "Review again");
        CommitsLabel.Text = T.Of("Commit", "Commits");
        FilesLabel.Text = T.Of("檔案", "Files");
        Push.Content = T.Of("推送到 origin", "Push to origin");
        PullRequest.Content = T.Of("開 PR（用 gh）", "Open a pull request (with gh)");
        NoPullRequest.Text = T.Of("找不到 gh 或 origin 不在 GitHub；推送後會附上開 PR 的連結。", "gh is missing or origin is not on GitHub; after pushing you get a link to open one.");
        NoHooks.Text = T.Of("推送不會執行你 repo 的 git hook。", "Pushing does not run your repository's git hooks.");
        PullRequestLabel.Text = T.Of("PR 標題與說明", "Pull request title and description");
        TitleBox.PlaceholderText = T.Of("標題", "Title");
        AutomationProperties.SetName(TitleBox, T.Of("PR 標題", "Pull request title"));
        AutomationProperties.SetName(BodyBox, T.Of("PR 說明", "Pull request description"));
        AutomationProperties.SetName(Reviewing, T.Of("正在查看", "Reviewing"));
        // Reading starts here, and an Enter that is still on its way hits nothing.
        Loaded += (_, _) => Scroller.Focus(FocusState.Programmatic);
    }

    bool IsWorking => review is { IsDelivering: true } || isAsking;
    bool OpensPullRequest => review?.Plan is { CanPush: true, CanOpenPullRequest: true } && Push.IsChecked == true && PullRequest.IsChecked == true;

    public void Show(RoomReview next, bool canEdit)
    {
        this.canEdit = canEdit;
        review = next;
        ChangesNotice.Text = next.Changes ?? "";
        ChangesNotice.Visibility = CommandLook.When(next.Changes is not null);
        ProblemNotice.Text = next.Problem ?? "";
        Problem.Visibility = CommandLook.When(next.Problem is not null);
        AgainButton.Visibility = CommandLook.When(next.Plan is null);
        Reviewing.IsActive = next.IsLoading;
        Reviewing.Visibility = CommandLook.When(next.IsLoading);
        Plan.Visibility = CommandLook.When(next.Plan is not null);
        if (next.Plan is { } plan && next.Number != filled)
        {
            // What the owner typed stays when only the branch has moved on.
            if (filled == 0 || next.Changes is null)
            {
                (Push.IsChecked, PullRequest.IsChecked) = (plan.CanPush, plan.CanPush && plan.CanOpenPullRequest);
                (TitleBox.Text, BodyBox.Text) = (next.Title, next.Body);
            }
            if (next.AsksAboutPushAgain) Push.IsChecked = false;
            if (filled != 0) Scroller.ChangeView(null, 0, null);
            filled = next.Number;
            ShowPlan(plan);
        }
        ShowState();
    }

    void ShowAction(bool cleanupOnly, bool gitDataOnly = false)
    {
        Heading.Text = gitDataOnly ? T.Of("只回收指揮室的 Git 資料", "Recycle Only the Room's Git Data") :
            cleanupOnly ? T.Of("重試本機回收", "Retry Local Recycling") : T.Of("交回分支", "Hand Back the Branch");
        Push.Visibility = PullRequest.Visibility = NoHooks.Visibility = CommandLook.When(!cleanupOnly);
        DeliverButton.Content = gitDataOnly ? T.Of("只回收 Git 資料", "Recycle Git Data Only") :
            cleanupOnly ? T.Of("重試回收", "Retry Recycling") : T.Of("交回", "Hand Back");
        AutomationProperties.SetName(Working, cleanupOnly ? T.Of("正在回收本機資料", "Recycling local data") : T.Of("正在交回", "Handing back"));
        Promise.Text = gitDataOnly
            ? T.Of("在原位置找不到工作樹。請確認你已將整個工作樹移到別處。若不確定，請取消。",
                   "The worktree is missing from its original location. Confirm that you moved the entire worktree. Cancel if unsure.")
            : cleanupOnly
            ? T.Of("重新核對後，只將本機工作樹和 Git 資料移到 AI Room 回收區，不會再次推送或開 PR。",
                   "After checking again, only the local worktree and Git data will move to AI Room Trash. No push or pull request will be repeated.")
            : T.Of("按下「交回」才會停止工作，並核對最新的交回內容。", "Hand Back stops the room and verifies the latest delivery details.");
    }

    void ShowPlan(ReviewPlan plan)
    {
        ShowAction(plan.CleanupOnly, plan.GitDataOnly);
        Facts.Show([
            (T.Of("分支", "Branch"), plan.Branch),
            (plan.CleanupOnly ? T.Of("交回", "Delivery") : T.Of("遠端", "Remote"), plan.CleanupOnly ? T.Of("本機分支已交回", "Branch handed back locally") :
                plan.Destinations.Count == 0 ? T.Of("沒有 origin，只會交回本機 repo。", "No origin: the branch only goes to your local repository.") : string.Join("\n", plan.Destinations)),
            (T.Of("改動", "Changes"), T.Of($"{plan.Commits.Count} 個 commit，{plan.Files.Count} 個檔案", $"{plan.Commits.Count} commits, {plan.Files.Count} files")),
        ]);
        Say(NothingNotice, plan.Commits.Count > 0 ? null : T.Of("這間指揮室還沒有任何 commit，沒有東西可以交回。", "This room has no commits yet: there is nothing to hand back."));
        Say(ExistsNotice, plan.CleanupOnly || !plan.BranchExists ? null : T.Of($"你的 repo 已經有 {plan.Branch}。只有它和這間指揮室的最新 commit 一樣時才會繼續；不一樣就會停下，不會覆蓋。",
            $"Your repository already has {plan.Branch}. Delivery goes on only if it matches this room's latest commit; otherwise it stops without overwriting."));
        var pending = plan.CleanupOnly
            ? T.Of($"工作樹有 {plan.Uncommitted.Count} 個未提交的改動，會保留在原處。", $"The worktree will stay in place with {plan.Uncommitted.Count} uncommitted changes.")
            : T.Of($"WIP 區還有 {plan.Uncommitted.Count} 個沒提交的改動，不會交回。WIP 區會保留，不會移到 AI Room 回收區：",
                   $"{plan.Uncommitted.Count} uncommitted changes in the worktree are not handed back. The worktree is kept, not moved to AI Room Trash:");
        Say(UncommittedNotice, plan.Uncommitted.Count == 0 ? null : pending
            + "\n" + string.Join("\n", plan.Uncommitted.Take(8)) + (plan.Uncommitted.Count > 8 ? "\n…" : ""));
        Say(IgnoredNotice, plan.IgnoredNotice);
        CommitsPart.Visibility = CommandLook.When(plan.Commits.Count > 0);
        Commits.Children.Clear();
        foreach (var commit in plan.Commits) Commits.Children.Add(Row(commit));
        FilesPart.Visibility = CommandLook.When(plan.Files.Count > 0);
        Files.Text = string.Join("\n", plan.Files);
        NoPullRequest.Visibility = CommandLook.When(plan is { CanPush: true, CanOpenPullRequest: false });
        Afterwards.Text = plan.GitDataOnly
            ? T.Of("只將這間指揮室的 Git 資料移到 AI Room 回收區。移走的檔案會保留，但將無法再使用原有的 Git 連結。不會推送或開 PR。",
                   "Only this room's Git data will move to AI Room Trash. The moved files will stay in place and their Git link will stop working. No push or pull request will run.")
            : plan.CleanupOnly ? T.Of("若有未提交或 Git 忽略的檔案，會保留工作樹。", "Uncommitted or ignored files prevent recycling.") :
            plan.Uncommitted.Count == 0 && plan.IgnoredNotice is null
            ? T.Of("交回後，WIP 區和這間指揮室的 Git 資料會移到 AI Room 回收區。", "Afterwards the worktree and this room's Git data go to AI Room Trash.")
            : T.Of("交回後，WIP 區會留在目前的位置。", "Afterwards the worktree stays where it is.");

        static void Say(Controls.StudioNotice notice, string? text)
        {
            notice.Text = text ?? "";
            notice.Visibility = CommandLook.When(text is not null);
        }
    }

    static Grid Row(ReviewCommit commit)
    {
        var hash = new TextBlock { Text = commit.Hash, Style = CommandLook.Style("StudioCaption"), FontFamily = CommandLook.Code, VerticalAlignment = VerticalAlignment.Center };
        var subject = new TextBlock { Text = commit.Subject, Style = CommandLook.Style("StudioBody"), TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis };
        var member = new TextBlock { Text = commit.Member, Style = CommandLook.Style("StudioCaption"), VerticalAlignment = VerticalAlignment.Center };
        ToolTipService.SetToolTip(subject, commit.Subject);
        Grid.SetColumn(subject, 1);
        Grid.SetColumn(member, 2);
        return new Grid { ColumnSpacing = 10, ColumnDefinitions = { new() { Width = GridLength.Auto }, new(), new() { Width = GridLength.Auto } }, Children = { hash, subject, member } };
    }

    void ShowState()
    {
        var plan = review?.Plan;
        Push.IsEnabled = canEdit && !IsWorking && plan is { CanPush: true };
        PullRequest.IsEnabled = canEdit && !IsWorking && plan is { CanPush: true, CanOpenPullRequest: true } && Push.IsChecked == true;
        TitleBox.IsEnabled = BodyBox.IsEnabled = AgainButton.IsEnabled = canEdit && !IsWorking;
        PullRequestPart.Visibility = CommandLook.When(OpensPullRequest);
        Working.IsActive = IsWorking;
        Working.Visibility = CommandLook.When(IsWorking);
        LeaveButton.Content = IsWorking ? T.Of("中止", "Stop") : T.Of("取消", "Cancel");
        LeaveButton.Style = CommandLook.Style(IsWorking ? "StudioDangerButton" : "StudioButton");
        DeliverButton.IsEnabled = canEdit && !IsWorking && plan is { Commits.Count: > 0 }
            && (!plan.CleanupOnly || plan.Uncommitted.Count == 0 && plan.IgnoredNotice is null)
            && (!OpensPullRequest || !string.IsNullOrWhiteSpace(TitleBox.Text));
    }

    void OnChoice(object sender, RoutedEventArgs args) => ShowState();
    void OnTitle(object sender, TextChangedEventArgs args) => ShowState();
    async void OnAgain(object sender, RoutedEventArgs args) => await caller.Do("review", new { room });

    async void OnDeliver(object sender, RoutedEventArgs args)
    {
        if (!canEdit || review is not { } shown || IsWorking) return;
        // The button beside it now stops the delivery: the keyboard must not end up there by itself.
        Scroller.Focus(FocusState.Programmatic);
        isAsking = true;
        ShowState();
        // The room says what came of it; when the branch had moved on, the new state is shown here.
        await caller.Ask<Outcome>("deliver", new
        {
            room, number = shown.Number, gitDataOnly = shown.Plan?.GitDataOnly == true,
            push = shown.Plan is { CanPush: true } && Push.IsChecked == true, openPullRequest = OpensPullRequest,
            title = TitleBox.Text, body = BodyBox.Text.Replace("\r\n", "\n").Replace('\r', '\n'),
        });
        isAsking = false;
        ShowState();
    }

    async void OnLeave(object sender, RoutedEventArgs args) => await caller.Do(IsWorking ? "stop" : "closeReview", new { room });

    async void OnKey(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key != VirtualKey.Escape) return;
        args.Handled = true;
        if (!IsWorking) await caller.Do("closeReview", new { room });
    }
}
