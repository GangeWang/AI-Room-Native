using AIROOMApp.Controls;
using AIROOMCore;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOMApp.Views;

public sealed partial class CommandRoomsPage : Page
{
    readonly Button newRoomButton = new() { Content = "新增指揮室…" };
    readonly Button cancelSetupButton = new() { Content = "取消準備" };
    readonly Button sendButton = new() { Content = "送出／繼續" };
    readonly Button stopButton = new() { Content = "停止作業" };
    readonly Button approveButton = new() { Content = "檢查核准…" };
    readonly Button deliverButton = new() { Content = "交回分支…" };
    readonly Button upgradeButton = new() { Content = "升級成專案…" };
    readonly StudioWrapPanel workButtons = new();
    Guid? displayedRoom;
    int activeTab;
    int renderQueued;

    public CommandRoomsPage()
    {
        InitializeComponent();
        newRoomButton.Style = (Style)Application.Current.Resources["StudioPrimaryButton"];
        newRoomButton.Click += OnNewRoom;
        cancelSetupButton.Click += (_, _) => App.CommandRooms.Cancel();
        SetupActions.Content = new StudioWrapPanel { Children = { newRoomButton, cancelSetupButton } };
        foreach (var button in new[] { sendButton, stopButton, approveButton, deliverButton, upgradeButton })
            workButtons.Children.Add(button);
        WorkActions.Content = workButtons;
        sendButton.Click += (_, _) => _ = ActAsync(SendAsync);
        stopButton.Click += (_, _) => App.CommandWork.Cancel();
        approveButton.Click += (_, _) => _ = ActAsync(room => CommandRoomDialogs.ApproveAsync(XamlRoot, room));
        deliverButton.Click += (_, _) => _ = ActAsync(room => CommandRoomDialogs.DeliverAsync(XamlRoot, room));
        upgradeButton.Click += (_, _) => _ = ActAsync(room => CommandRoomDialogs.UpgradeAsync(XamlRoot, room));
        HistoryTabs.SelectedItem = ConversationTab;
        RenderRooms();
        Loaded += (_, _) =>
        {
            App.CommandRooms.Changed += OnSetupChanged;
            App.CommandWork.Changed += OnSetupChanged;
        };
        Unloaded += (_, _) =>
        {
            App.CommandRooms.Changed -= OnSetupChanged;
            App.CommandWork.Changed -= OnSetupChanged;
        };
    }

    async Task ActAsync(Func<CommandRoomHistory, Task> action)
    {
        if (RoomPicker.SelectedItem is not CommandRoomHistory room) return;
        try { await action(room); }
        catch (Exception error) { App.Model.StatusMessage = error.Message; }
        finally { RenderRooms(room.Id); }
    }

    async Task SendAsync(CommandRoomHistory room)
    {
        var message = OwnerMessage.Text;
        await App.CommandWork.SendAsync(room.Id, message);
        if (OwnerMessage.Text == message && (RoomPicker.SelectedItem as CommandRoomHistory)?.Id == room.Id)
            OwnerMessage.Text = "";
    }

    void OnSetupChanged()
    {
        if (Interlocked.Exchange(ref renderQueued, 1) != 0) return;
        if (!DispatcherQueue.TryEnqueue(() =>
        {
            Interlocked.Exchange(ref renderQueued, 0);
            RenderRooms();
        })) Interlocked.Exchange(ref renderQueued, 0);
    }

    void RenderRooms(Guid? preferred = null)
    {
        preferred ??= (RoomPicker.SelectedItem as CommandRoomHistory)?.Id;
        var (rooms, unreadable) = CommandRoomHistory.Read(App.Model.Archive.CommandRooms);
        UnreadableNotice.Text = $"有 {unreadable} 筆紀錄無法顯示，原始資料已保留。";
        UnreadableNotice.Visibility = unreadable > 0 ? Visibility.Visible : Visibility.Collapsed;
        RoomPicker.Visibility = rooms.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        Empty.Visibility = rooms.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        RoomDetail.Visibility = rooms.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        RoomPicker.ItemsSource = rooms;
        if (rooms.Count > 0) RoomPicker.SelectedItem = rooms.FirstOrDefault(room => room.Id == preferred) ?? rooms[0];
        UpdateSetupControls();
    }

    void UpdateSetupControls()
    {
        var busy = App.CommandWork.IsBusy;
        newRoomButton.IsEnabled = App.Model.StorageAvailable && !App.CommandRooms.IsPreparing && !busy;
        cancelSetupButton.Visibility = App.CommandRooms.IsPreparing ? Visibility.Visible : Visibility.Collapsed;
        stopButton.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        var room = RoomPicker.SelectedItem as CommandRoomHistory;
        var record = room is not null && App.CommandWork.IsLocal(room) ? App.CommandWork.Room(room.Id) : null;
        var canAct = record is not null && !busy && !App.CommandRooms.IsPreparing;
        var pending = record is not null && room?.Approvals.Any(card => card.Decision is null && card.Reason != "remote") == true;
        OwnerMessage.Visibility = record is { Status: "paused" or "running" } && activeTab == 0
            ? Visibility.Visible : Visibility.Collapsed;
        sendButton.Visibility = OwnerMessage.Visibility;
        sendButton.IsEnabled = (canAct || record is not null && App.CommandWork.CanPost(record.Id)) && !pending && record?.Project is null && record?.Delivery is null;
        approveButton.Visibility = pending ? Visibility.Visible : Visibility.Collapsed;
        approveButton.IsEnabled = canAct;
        deliverButton.Visibility = record is not null && activeTab == 3 ? Visibility.Visible : Visibility.Collapsed;
        deliverButton.IsEnabled = canAct && !pending && record?.Project is null && record?.Delivery?.Retired != true;
        upgradeButton.Visibility = record is not null && activeTab == 3 ? Visibility.Visible : Visibility.Collapsed;
        upgradeButton.IsEnabled = canAct && !pending && record is { Project: null, Delivery: null };
        workButtons.InvalidateMeasure();
    }

    async void OnNewRoom(object sender, RoutedEventArgs args)
    {
        if (App.Window is not { } window) return;
        newRoomButton.IsEnabled = false;
        Guid? created = null;
        try
        {
            if (await new CommandRoomCreationDialog().ShowAsync(XamlRoot, window) is not { } request) return;
            var setup = App.CommandRooms.CreateAsync(request.Draft, request.Repository);
            UpdateSetupControls();
            var result = await setup;
            created = result.Id;
            App.Model.StatusMessage = result.Error ?? "指揮室的 Git 工作區已準備完成。";
        }
        catch (Exception error)
        {
            App.Model.StatusMessage = error.Message;
        }
        finally
        {
            RenderRooms(created);
        }
    }

    void OnRoomSelectionChanged(object sender, SelectionChangedEventArgs args)
    {
        if (RoomPicker.SelectedItem is not CommandRoomHistory room) return;
        RoomDetail.Visibility = Visibility.Visible;
        var budget = room.BudgetLimit == 0
            ? $"已用 {room.BudgetUsed} 次（無上限）" : $"已用 {room.BudgetUsed}／{room.BudgetLimit} 次";
        RoomStatus.Text = Join(" · ", MemberName(room.Commander),
            room.Status == "running" && App.CommandWork.IsBusy ? "進行中" : RoomState(room), budget, Time(room.UpdatedAt));
        RoomWorkspace.Text = Join(" · ", room.Folder, room.Branch);
        RoomWorkspace.Visibility = VisibleText(RoomWorkspace.Text);
        RenderHistory(room);
        UpdateSetupControls();
        if (displayedRoom != room.Id)
        {
            displayedRoom = room.Id;
            StudioMotion.RevealDetail(RoomDetail);
        }
    }

    void OnTabChanged(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        var previous = activeTab;
        activeTab = sender.SelectedItem == TasksTab ? 1
            : sender.SelectedItem == ApprovalsTab ? 2 : sender.SelectedItem == DeliveryTab ? 3 : 0;
        if (RoomPicker.SelectedItem is not CommandRoomHistory room) return;
        RenderHistory(room);
        UpdateSetupControls();
        if (previous != activeTab)
            StudioMotion.RevealTab(HistoryList.Visibility == Visibility.Visible ? HistoryList : EmptyTab, previous, activeTab);
    }

    void RenderHistory(CommandRoomHistory room)
    {
        var rows = (activeTab switch
        {
            1 => room.Tasks.OrderBy(task => task.IsFinished)
                .ThenByDescending(task => task.IsFinished ? task.At : null).Select(TaskRow),
            2 => room.Approvals.OrderByDescending(approval => approval.At).Select(ApprovalRow),
            3 => DeliveryRows(room),
            _ => ConversationRows(room),
        }).ToArray();
        HistoryList.ItemsSource = rows;
        EmptyTab.Text = activeTab switch
        {
            1 => "還沒有任務。",
            2 => "還沒有核准紀錄。",
            3 => "還沒有交付紀錄。",
            _ => "還沒有對話。",
        };
        EmptyTab.Visibility = rows.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        HistoryList.Visibility = rows.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    static IEnumerable<HistoryRow> ConversationRows(CommandRoomHistory room)
    {
        if (!string.IsNullOrWhiteSpace(room.Goal)) yield return new("房間目標", room.Goal, "");
        foreach (var entry in room.Entries) yield return EntryRow(entry);
    }

    static HistoryRow EntryRow(CommandHistoryEntry entry) => new(Join(" · ",
        entry.Kind switch
        {
            "owner" => "擁有者",
            "dispatch" => "派工",
            "taskResult" => "任務結果",
            "approval" => "核准",
            "system" => "系統",
            _ => entry.Author.Length > 0 ? MemberName(entry.Author) : "訊息",
        }, Time(entry.At)), entry.Body, "");

    static HistoryRow TaskRow(CommandHistoryTask task) => new(Join(" · ", MemberName(task.Member),
        task.Status switch
        {
            "queued" => "排隊中", "running" => "執行中", "waitingQuota" => "等額度",
            "done" => "完成", "failed" => "失敗", "cancelled" => "已中止", "interrupted" => "已中斷",
            _ => "未知狀態",
        }, Time(task.At)),
        Join("\n\n", task.Instruction, task.Result),
        Join("\n", Labeled("預計改動", task.DeclaredFiles), Labeled("提交", task.Commits),
            Labeled("未申請的變更", task.UnclaimedChanges)));

    static HistoryRow ApprovalRow(CommandHistoryApproval approval) => new(Join(" · ",
        approval.Action switch
        {
            "commit" => "提交檔案", "spend" => "調整預算", "touch" => "存取檔案",
            "push" => "推送分支", "openPullRequest" => "交回分支", _ => "核准請求",
        },
        approval.Decision switch
        {
            null => "待核准", "approved" => "已核准", "rejected" => "已拒絕", "expired" => "已失效",
            _ => "未知結果",
        }, Time(approval.At)),
        Join("\n", approval.Target, approval.Message), approval.Reason switch
        {
            "deletesFile" => "刪除檔案", "largeRemoval" => "大量刪除內容", "sensitivePath" => "敏感檔案",
            "remote" => "遠端操作", "outsideWorktree" => "超出工作區", "budgetExhausted" => "已達預算上限",
            _ => "",
        });

    static IEnumerable<HistoryRow> DeliveryRows(CommandRoomHistory room)
    {
        if (room.Delivery is not { } delivery) yield break;
        yield return new(Join(" · ", delivery.Branch, delivery.Pushed ? "已推送" : "已記錄交付", Time(delivery.At)),
            Join("\n", delivery.Head, delivery.PullRequestUrl.Length > 0 ? delivery.PullRequestUrl : delivery.CompareUrl,
                delivery.RetainedFolder),
            string.Join("\n", delivery.Problems));
    }

    static string RoomState(CommandRoomHistory room) => room.Status switch
    {
        "preparing" => room.Branch.Length == 0 ? "還沒開始" : "準備中",
        "running" => "匯入時進行中", "paused" => "已暫停", "finished" => "已完成", "stopped" => "已結束",
        _ => "未知狀態",
    };

    static string MemberName(string id) => id.Length == 0 ? "" : App.Model.MemberName(new MemberID(id));
    static string Time(DateTimeOffset? time) => time?.ToLocalTime().ToString("g") ?? "";
    static string Join(string separator, params string[] values) =>
        string.Join(separator, values.Where(value => !string.IsNullOrWhiteSpace(value)));
    static string Labeled(string label, IReadOnlyList<string> values) =>
        values.Count > 0 ? $"{label}　{string.Join("、", values)}" : "";
    static Visibility VisibleText(string value) =>
        string.IsNullOrWhiteSpace(value) ? Visibility.Collapsed : Visibility.Visible;

    public sealed record HistoryRow(string Heading, string Body, string Detail)
    {
        public Visibility BodyVisibility => VisibleText(Body);
        public Visibility DetailVisibility => VisibleText(Detail);
    }
}
