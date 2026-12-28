using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>One command room: the goal, branch, budget and controls on top, the conversation with what waits for
/// the owner on the left and the tasks on the right. A narrow window shows one of the two at a time.</summary>
internal sealed partial class CommandRoomPane : UserControl
{
    sealed record Upgrade(Guid Project);

    /// <summary>Below this the conversation and the board do not fit beside each other.</summary>
    const double Narrow = 600;

    readonly CommandCaller caller;
    readonly KeyedChildren<CommandApprovalCard> cards;
    readonly CommandBudgetFlyout budget;
    IReadOnlyDictionary<string, RoomPerson> people = new Dictionary<string, RoomPerson>();
    IReadOnlyList<RoomApproval> approvals = [];
    RoomState? room;
    RoomControls controls = new(false, false, false, false, false, false, false);
    CommandDeliveryPane? review;
    bool canEdit, isGoalOpen, isSending, showsBoard, isNarrow;

    public CommandRoomPane(CommandCaller caller, string id, string draft)
    {
        InitializeComponent();
        (this.caller, Id) = (caller, id);
        cards = new(Approvals, _ => Card());
        CommandLook.Name(PauseButton, "\uE769", T.Of("暫停", "Pause"), T.Of("不開始新任務，也不送訊息給指揮官；執行中的任務會做完。", "No new task starts and the commander gets no messages; running tasks finish."));
        CommandLook.Name(StopButton, "\uE71A", T.Of("中止", "Stop"), T.Of("停下指揮官和所有任務，釋放所有鎖。沒提交的改動留在 WIP 區。", "Stops the commander and every task and releases every lock. Uncommitted changes stay in the worktree."));
        AutomationProperties.SetName(MoreButton, T.Of("更多動作", "More actions"));
        ToolTipService.SetToolTip(MoreButton, T.Of("更多", "More"));
        AutomationProperties.SetName(Starting, T.Of("正在開始", "Starting"));
        UpgradeItem.Text = T.Of("升級成專案…", "Upgrade to a Project…");
        EndItem.Text = T.Of("結束這間指揮室…", "End This Room…");
        ToolTipService.SetToolTip(Commander, T.Of("指揮官", "Commander"));
        ToolTipService.SetToolTip(Branch, T.Of("這間指揮室的分支", "This room's branch"));
        ToolTipService.SetToolTip(BudgetButton, T.Of("調整預算", "Change the budget"));
        Upgraded.Text = T.Of("已升級成專案，到「專案」繼續。", "Upgraded to a project: carry on in Projects.");
        AutomationProperties.SetName(DismissButton, T.Of("關閉錯誤訊息", "Dismiss the error"));
        ToolTipService.SetToolTip(DismissButton, T.Of("關閉", "Dismiss"));
        SendButton.Content = T.Of("送出", "Send");
        ToolTipService.SetToolTip(SendButton, T.Of("Enter 送出，Shift+Enter 換行", "Enter sends, Shift+Enter starts a new line"));
        budget = new CommandBudgetFlyout(limit => caller.Do("setBudget", new { room = Id, limit }));
        BudgetButton.Flyout = budget.Flyout;
        Delivery.Refused += caller.Station.Refuse;
        Composer.Label = T.Of("跟指揮官說", "Message to the commander");
        Composer.Replace(draft);
        Composer.Typed += _ => ShowSend();
        Composer.ComposingChanged += OnComposing;
        Composer.PreviewKeyDown += OnComposerKey;
    }

    public string Id { get; }
    /// <summary>What is written and not sent, for when the owner comes back to this room.</summary>
    public string Draft => Composer.Text;

    public void Show(HostView view, Changes changes)
    {
        if (changes.Any("room")) room = view.Value<RoomState>("room");
        if (room is null) return;
        canEdit = view.Value<bool>("canEdit");
        controls = view.Value<RoomControls>("controls")!;
        var isPeopleChange = changes.Any("people", "ownerName");
        if (isPeopleChange) people = view.Value<IReadOnlyList<RoomPerson>>("people")!.ToDictionary(person => person.Id);
        if (changes.Any("log", "people", "ownerName"))
            Log.Show(view.Entries("log"), new LogSetting(caller.Station.Art, people, view.Value<string>("ownerName") ?? "", room.Commander), isPeopleChange);
        if (changes.Any("tasks", "people")) Board.ShowTasks(view.Entries("tasks"), people, caller.Station.Art, isPeopleChange);
        if (changes.Any("decided")) Board.ShowDecisions(view.Entries<RoomDecision>("decided"));
        if (changes.Any("approvals")) approvals = view.Entries<RoomApproval>("approvals");
        if (changes.Any("delivery"))
        {
            var delivery = view.Value<RoomDelivery>("delivery");
            Delivery.Visibility = CommandLook.When(delivery is not null);
            if (delivery is not null) Delivery.Show(delivery);
        }
        if (changes.Any("error"))
        {
            var error = view.Value<string>("error");
            Problem.Visibility = CommandLook.When(error is not null);
            ProblemText.Text = error ?? "";
        }
        ShowHeader();
        ShowApprovals();
        ShowComposer();
        ShowReview(view.Value<RoomReview>("review"));
    }

    // Header

    void ShowHeader()
    {
        TitleText.Text = room!.Title;
        ToolTipService.SetToolTip(TitleText, room.Title);
        (Status.Text, Status.Tone) = CommandLook.Room(room.Status, room.Branch.Length > 0);
        GoalText.Text = room.Goal;
        AutomationProperties.SetName(GoalButton, T.Of("目標：", "Goal: ") + room.Goal);
        ToolTipService.SetToolTip(GoalButton, isGoalOpen ? T.Of("收起目標", "Collapse the goal") : T.Of("展開完整目標", "Show the whole goal"));
        CommanderName.Text = people.GetValueOrDefault(room.Commander)?.Name ?? room.Commander;
        AutomationProperties.SetName(CommanderName, T.Of($"指揮官：{CommanderName.Text}", $"Commander: {CommanderName.Text}"));
        BranchName.Text = room.Branch;
        Branch.Visibility = CommandLook.When(room.Branch.Length > 0);
        BudgetText.Text = CommandLook.Budget(room.Used, room.Limit);
        AutomationProperties.SetName(BudgetButton, T.Of($"預算：{BudgetText.Text}，調整預算", $"Budget: {BudgetText.Text}. Change the budget"));
        BudgetButton.IsEnabled = canEdit && !room.HasEnded;
        BudgetArrow.Visibility = CommandLook.When(!room.HasEnded);
        budget.Show(room.Used, room.Limit);
        Upgraded.Visibility = CommandLook.When(room.IsUpgraded);
        Starting.IsActive = controls.IsStarting;
        Starting.Visibility = CommandLook.When(controls.IsStarting);
        PauseButton.Visibility = CommandLook.When(controls.CanPause);
        CommandLook.Name(StartButton, "\uE768", room.Branch.Length == 0 ? T.Of("開始", "Start") : T.Of("繼續", "Continue"), controls.IsOpen
            ? T.Of("讓房間繼續派工。", "Let the room hand out work again.")
            : T.Of("開一段新的指揮官對話，附上目前的紀錄和任務摘要。", "Starts a new commander conversation with a summary of the log and tasks."));
        StartButton.Visibility = CommandLook.When(!room.HasEnded && !controls.CanPause);
        StartButton.IsEnabled = canEdit && controls.CanStart;
        // One filled button on the screen: what waits for the owner comes first.
        StartButton.Style = CommandLook.Style(approvals.Count == 0 ? "StudioPrimaryButton" : "StudioButton");
        StopButton.Visibility = CommandLook.When(controls.CanStop);
        ReviewItem.Text = controls.CleanupOnly ? T.Of("重試回收工作樹…", "Retry Recycling the Worktree…")
                                               : T.Of("交回分支…", "Hand Back the Branch…");
        ReviewItem.IsEnabled = canEdit && controls.CanDeliver;
        UpgradeItem.IsEnabled = canEdit && controls.CanUpgrade;
        EndItem.Visibility = EndLine.Visibility = CommandLook.When(!room.HasEnded);
        EndItem.IsEnabled = canEdit;
        ShowSides();
    }

    /// <summary>The name gives way to the state and the buttons, and is cut before it is pushed out.</summary>
    void OnTitleSizeChanged(object sender, SizeChangedEventArgs args) => TitleText.MaxWidth = Math.Max(80, TitleRow.ActualWidth - Actions.ActualWidth - 124);

    void OnGoal(object sender, RoutedEventArgs args)
    {
        isGoalOpen = !isGoalOpen;
        GoalText.MaxLines = isGoalOpen ? 0 : 2;
        ShowHeader();
    }

    async void OnPause(object sender, RoutedEventArgs args) => await caller.Do("pause", new { room = Id });
    async void OnStart(object sender, RoutedEventArgs args) => await caller.Do("start", new { room = Id });
    async void OnStop(object sender, RoutedEventArgs args) => await caller.Do("stop", new { room = Id });
    async void OnDismiss(object sender, RoutedEventArgs args) => await caller.Do("clearError", new { });
    void OnReview(object sender, RoutedEventArgs args) => Review();
    async void Review() => await caller.Do("review", new { room = Id });

    async void OnUpgrade(object sender, RoutedEventArgs args)
    {
        if (!await CommandQuestion.Ask(XamlRoot, T.Of("升級成專案？", "Upgrade to a project?"),
                T.Of("這間指揮室會結束並留作紀錄。新專案用它的 WIP 區當資料夾，成員是指揮官和房裡的成員，從討論開始走專案的步驟。",
                    "This room ends and stays as a record. The new project uses its worktree as the folder, with the commander and the room's members, and starts from the discussion."),
                T.Of("升級", "Upgrade"))) return;
        var window = MainWindow.Of(this);
        if (await caller.Ask<Upgrade>("upgrade", new { room = Id }) is { } made && IsLoaded) window?.Open(new SidebarTarget.Project(made.Project));
    }

    async void OnEnd(object sender, RoutedEventArgs args)
    {
        if (room is not { } shown) return;
        if (await Dialogs.Confirm(XamlRoot, T.Of("結束這間指揮室？", "End this command room?"),
                T.Of($"指揮官和所有任務都會停下，之後不能再繼續。分支 {shown.Branch} 和 WIP 區都留在原處，不會刪除。",
                    $"The commander and every task stop, and the room cannot be continued. The branch {shown.Branch} and the worktree stay where they are."), T.Of("結束", "End")))
            await caller.Do("end", new { room = Id });
    }

    // Approvals

    CommandApprovalCard Card()
    {
        var card = new CommandApprovalCard();
        card.Decided += Decide;
        card.ReviewRequested += Review;
        return card;
    }

    void ShowApprovals()
    {
        ApprovalsPart.Visibility = CommandLook.When(approvals.Count > 0);
        var known = approvals.ToDictionary(approval => approval.Id);
        cards.Show([.. known.Keys], (id, card) => card.Show(known[id], room!, known[id].Member is { } member ? people.GetValueOrDefault(member) : null,
            caller.Station.Art, id == approvals[0].Id, canEdit, controls.CanDeliver));
    }

    async void Decide(RoomApproval approval, bool isApproved, int? limit)
    {
        // The card goes away, and the keyboard must not land on the button of the next one.
        if (Composer.IsReadOnly) Log.TakeKeyboard(); else Composer.TakeKeyboard();
        await caller.Do("decide", new { room = Id, approval = approval.Id, content = approval.Content, approve = isApproved, budgetLimit = limit });
    }

    // Writing

    /// <summary>True until the key press that ended a composition is over.</summary>
    bool isComposing;

    void OnComposing()
    {
        if (Composer.IsComposing) isComposing = true;
        else DispatcherQueue.TryEnqueue(() => isComposing = Composer.IsComposing);
        ShowSend();
    }

    void ShowComposer()
    {
        Composer.Placeholder = room!.HasEnded ? T.Of("這間指揮室已結束", "This room has ended") : T.Of("跟指揮官說…", "Tell the commander…");
        Composer.IsReadOnly = !canEdit || room.HasEnded || isSending;
        ToolTipService.SetToolTip(Writing, room.Status == "running" || room.HasEnded ? null
            : T.Of("房間沒在進行時，訊息會記在紀錄裡，繼續時一起交給指揮官。", "While the room is not running, your message is kept in the log and handed to the commander when it continues."));
        ShowSend();
    }

    bool CanSend => !Composer.IsReadOnly && !Composer.IsComposing && !isSending && !string.IsNullOrWhiteSpace(Composer.Text);
    void ShowSend() => SendButton.IsEnabled = CanSend;
    void OnSend(object sender, RoutedEventArgs args) => Send();

    void OnComposerKey(object sender, KeyRoutedEventArgs args)
    {
        if (isComposing || !CommandKeys.IsPlainEnter(args)) return;
        args.Handled = true;
        if (!args.KeyStatus.WasKeyDown) Send();
    }

    async void Send()
    {
        if (!CanSend) return;
        isSending = true;
        ShowComposer();
        // A text box can write a line break made with Shift+Enter in its own way.
        if (await caller.Do("send", new { room = Id, text = Composer.Text.Replace('\v', '\n').Trim() }))
        {
            Composer.Replace("");
            Log.GoToEnd();
        }
        isSending = false;
        ShowComposer();
    }

    // Layout

    void OnSizeChanged(object sender, SizeChangedEventArgs args) => ShowSides();

    void ShowSides()
    {
        isNarrow = ActualWidth is > 0 and < Narrow;
        // Two cards at most, and never more than about half of a low window.
        if (ActualHeight > 0) ApprovalsView.MaxHeight = Math.Clamp(ActualHeight * 0.45, 170, 340);
        BoardButton.Visibility = CommandLook.When(isNarrow);
        var waiting = approvals.Count;
        BoardButton.Content = !showsBoard ? T.Of("看任務", "Tasks") : waiting == 0 ? T.Of("看對話", "Conversation") : T.Of($"看對話（{waiting}）", $"Conversation ({waiting})");
        var (talk, board) = (!isNarrow || !showsBoard, !isNarrow || showsBoard);
        Talk.Visibility = CommandLook.When(talk);
        BoardPart.Visibility = CommandLook.When(board);
        TalkColumn.Width = talk ? new GridLength(1, GridUnitType.Star) : new GridLength(0);
        BoardColumn.Width = !board ? new GridLength(0) : isNarrow ? new GridLength(1, GridUnitType.Star) : new GridLength(ActualWidth < 720 ? 270 : 320);
        BoardPart.BorderThickness = new Thickness(isNarrow ? 0 : 1, 0, 0, 0);
    }

    void OnBoard(object sender, RoutedEventArgs args)
    {
        showsBoard = !showsBoard;
        ShowSides();
    }

    /// <summary>Handing back takes the whole pane, so that nothing else can be pressed meanwhile.</summary>
    void ShowReview(RoomReview? next)
    {
        if (next is null && review is not null)
        {
            ReviewPart.Content = review = null;
            RoomPart.Visibility = Visibility.Visible;
            ReviewPart.Visibility = Visibility.Collapsed;
            Log.TakeKeyboard();
        }
        if (next is null) return;
        if (review is null)
        {
            ReviewPart.Content = review = new CommandDeliveryPane(caller, Id, room!.Title, controls.CleanupOnly);
            ReviewPart.Visibility = Visibility.Visible;
            RoomPart.Visibility = Visibility.Collapsed;
        }
        review.Show(next, canEdit);
    }
}
