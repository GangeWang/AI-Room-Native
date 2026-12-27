using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Pages.Schedules;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages;

/// <summary>Reminders and timed messages, their results, and when members speak up in the lounge by themselves.
/// A key names the schedule to open the form for.</summary>
public sealed partial class SchedulesPage : HostPage
{
    readonly KeyedChildren<ScheduleRow> rows;
    IReadOnlyDictionary<string, ScheduleItem> schedules = new Dictionary<string, ScheduleItem>();
    IdleChat chat = new(false, 60, 1);
    bool isShowing, isFirst = true;

    public SchedulesPage()
    {
        InitializeComponent();
        rows = new KeyedChildren<ScheduleRow>(Rows, _ => NewRow());
    }

    protected override string ViewName => "schedules";

    protected override void Opened()
    {
        Header.Title = T.Of("排程與自動對話", "Schedules & Auto Chat");
        // The Mac app goes on in the menu bar; this one ends with its window.
        Header.Description = T.Of("只有 App 執行時才檢查；錯過的觸發不補發。", "Checked only while the app runs; missed triggers are never replayed.");
        Form.Open(Station);
        ListTitle.Text = T.Of("現有任務", "Schedules");
        PauseText.Text = T.Of("全部暫停", "Pause all");
        AutomationProperties.SetName(PauseSwitch, PauseText.Text);
        ToolTipService.SetToolTip(PauseSwitch, T.Of("暫停期間到點的任務會跳過，恢復後也不補發。", "Triggers that come due while paused are skipped and not replayed."));
        NoSchedules.Text = T.Of("尚未建立排程", "No schedules yet");
        RunsTitle.Text = T.Of("最近觸發", "Recent triggers");
        NoRuns.Text = T.Of("暫無觸發記錄。", "No triggers yet.");
        OpeningTitle.Text = T.Of("每日開場", "Daily greeting");
        OpeningText.Text = T.Of("每天第一次打開 AI Room 時，由成員輪流在茶歇室問候你", "The first time you open AI Room each day, a member greets you in the lounge");
        AutomationProperties.SetName(OpeningBox, OpeningText.Text);
        OpeningNote.Text = T.Of("從下一天開始生效；會提到昨天房間裡確實說過的事，不會編造。每次一則、一次呼叫。",
            "Starts the next day. It may mention what was actually said in the room yesterday. One line, one call.");
        ChatTitle.Text = T.Of("成員閒聊", "Member small talk");
        ChatText.Text = T.Of("兩位成員依作息和關係設定，在茶歇室輕鬆聊兩句", "Two members exchange two lines in the lounge, based on their routines and relations");
        AutomationProperties.SetName(ChatBox, ChatText.Text);
        ChatEvery.Text = T.Of("每", "Every");
        ChatMinutes.Text = T.Of("分鐘", "min");
        AutomationProperties.SetName(ChatInterval, T.Of("間隔幾分鐘", "Minutes between chats"));
        ChatAtMost.Text = T.Of("每天上限", "Daily cap");
        ChatTimes.Text = T.Of("次", "");
        AutomationProperties.SetName(ChatLimit, T.Of("每天上限幾次", "Daily cap"));
        ChatNote.Text = T.Of("若想讓 Claude 和 Codex 長時間互相接話、回應觀眾，請到「直播間」開始 AI 直播。",
            "For continuous multi-agent co-hosting and viewer comments, go live from the Live Room.");
    }

    protected override void Show(Changes changes)
    {
        var storage = View.Value<string>("storage");
        var (canSave, canEdit) = (storage == "saved", storage != "unavailable");
        if (changes.Any("storage"))
        {
            StorageNotice.Visibility = When(!canSave);
            StorageNotice.Text = canEdit
                ? T.Of("目前只在記憶體中編輯，無法建立或修改排程。開關與刪除只在本次開啟期間有效。",
                    "Schedules cannot be created or edited in memory-only mode. Toggles and deletions last only for this session.")
                : T.Of("存檔暫時無法使用，排程與自動對話設定僅供查看。", "Saving is unavailable. Schedules and automatic chat settings are read-only.");
            Form.IsEnabled = canSave;
            PauseSwitch.IsEnabled = OpeningBox.IsEnabled = canEdit;
        }
        if (changes.Any("members", "interval")) Form.Show(View.Entries<ScheduleMember>("members"), View.Value<IntervalRange>("interval")!);
        if (changes.Any("schedules", "storage")) ShowSchedules(canSave, canEdit);
        if (changes.Any("runs"))
        {
            var runs = View.Entries<ScheduleRun>("runs");
            NoRuns.Visibility = When(runs.Count == 0);
            Runs.Visibility = When(runs.Count > 0);
            Runs.Show(runs);
        }
        ShowSwitches();
        // The core leaves small talk alone while a show is on.
        ChatBox.IsEnabled = ChatInterval.IsEnabled = ChatLimit.IsEnabled = canEdit && !View.Value<bool>("isLive");
        if (isFirst && schedules.GetValueOrDefault(Target.Key) is { } wanted && canSave) Form.Edit(wanted);
        isFirst = false;
    }

    void OnShowSchedules(object sender, RoutedEventArgs args)
    {
        if (PauseSwitch.IsEnabled) PauseSwitch.Focus(FocusState.Programmatic);
        // Align the whole card. The pause switch extends above the title.
        ScheduleList.StartBringIntoView(new BringIntoViewOptions { VerticalAlignmentRatio = 0 });
    }

    void ShowSchedules(bool canSave, bool canEdit)
    {
        schedules = View.Entries("schedules").ToDictionary(entry => entry.Key, entry => Client.HostView.Read<ScheduleItem>(entry.Value), StringComparer.OrdinalIgnoreCase);
        ShowSchedulesButton.Content = T.Of($"查看排程（{schedules.Count}）", $"Schedules ({schedules.Count})");
        ShowSchedulesButton.Visibility = When(schedules.Count > 0);
        NoSchedules.Visibility = When(schedules.Count == 0);
        Rows.Visibility = When(schedules.Count > 0);
        rows.Show([.. schedules.Keys], (id, row) =>
        {
            row.Show(schedules[id], canSave);
            row.IsEnabled = canEdit;
        });
    }

    /// <summary>What was refused goes back to what is true.</summary>
    void ShowSwitches()
    {
        isShowing = true;
        PauseSwitch.IsOn = View.Value<bool>("isPaused");
        OpeningBox.IsChecked = View.Value<bool>("dailyOpening");
        chat = View.Value<IdleChat>("idleChat")!;
        ChatBox.IsChecked = chat.IsOn;
        (ChatInterval.Value, ChatLimit.Value) = (chat.IntervalMinutes, chat.DailyLimit);
        isShowing = false;
    }

    ScheduleRow NewRow()
    {
        var row = new ScheduleRow();
        row.EditAsked += item => { Form.Edit(item); Form.TakeKeyboard(); };
        row.Switched += async (item, isOn) => { if (!await Station.Do("schedules.setOn", new { id = item.Id, isOn })) row.Show(item, true); };
        row.DeleteAsked += Delete;
        return row;
    }

    async void Delete(ScheduleItem item)
    {
        if (!await Dialogs.Confirm(XamlRoot, T.Of($"刪除「{item.Name}」？", $"Delete “{item.Name}”?"),
                T.Of("這個排程不會再觸發，也無法復原。", "This schedule will not run again. This cannot be undone."), T.Of("刪除排程", "Delete schedule"))) return;
        if (await Station.Do("schedules.delete", new { id = item.Id }) && Form.Editing == item.Id) Form.Reset();
    }

    async void OnPauseToggled(object sender, RoutedEventArgs args)
    {
        if (isShowing || PauseSwitch.IsOn == View.Value<bool>("isPaused")) return;
        if (!await Station.Do("schedules.pauseAll", new { isOn = PauseSwitch.IsOn })) ShowSwitches();
    }

    async void OnOpeningClicked(object sender, RoutedEventArgs args)
    {
        if (!await Station.Do("schedules.setDailyOpening", new { isOn = OpeningBox.IsChecked == true })) ShowSwitches();
    }

    void OnChatClicked(object sender, RoutedEventArgs args) => SaveChat();

    void OnChatNumber(NumberBox sender, NumberBoxValueChangedEventArgs args)
    {
        if (isShowing) return;
        // An emptied field goes back to what it was.
        if (double.IsNaN(args.NewValue)) ShowSwitches(); else SaveChat();
    }

    async void SaveChat()
    {
        var wanted = new IdleChat(ChatBox.IsChecked == true, (int)ChatInterval.Value, (int)ChatLimit.Value);
        if (wanted != chat && !await Station.Do("schedules.setIdleChat", wanted)) ShowSwitches();
    }
}
