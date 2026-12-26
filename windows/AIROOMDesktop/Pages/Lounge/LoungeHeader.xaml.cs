using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Lounge;

/// <summary>The topic, how it is talked about, who is there and what the room is doing.</summary>
public sealed partial class LoungeHeader : UserControl
{
    Workstation station = null!;
    LoungeState state = null!;
    readonly KeyedChildren<PresenceBox> present;

    public LoungeHeader()
    {
        InitializeComponent();
        present = new KeyedChildren<PresenceBox>(Present, id => new PresenceBox(isPresent => Ask("setPresent", new { room = Room, agent = id, isPresent })));
    }

    Guid Room => state.Room?.Id ?? default;

    public void Open(Workstation station)
    {
        this.station = station;
        TopicMenu.Opening += (_, _) => FillTopics();
        MinutesMenu.Opening += (_, _) => FillMinutes();
        ToolTipService.SetToolTip(TopicButton, T.Of("切換話題。同一段歷史供所有在場成員閱讀，完成的回覆會接續傳給下一位。",
            "Switch topics. Everyone present reads the same transcript; each finished reply goes to the next."));
        NewTopicText.Text = T.Of("新話題", "New topic");
        AutomationProperties.SetName(NewTopicButton, NewTopicText.Text);
        CarryOverItem.Text = T.Of("開新話題（帶入目前話題的摘要）", "New topic (carry over a summary)");
        StartFreshItem.Text = T.Of("開新話題（不再延續）", "New topic (start fresh)");
        var more = T.Of("更多", "More");
        AutomationProperties.SetName(MoreButton, more);
        ToolTipService.SetToolTip(MoreButton, more);
        CompressItem.Text = T.Of("壓縮上下文", "Compress context");
        ExportItem.Text = T.Of("匯出聊天室（Markdown）", "Export room (Markdown)");
        ClearItem.Text = T.Of("清空當前話題", "Clear this topic");
        StyleChoice.Offer(("chat", T.Of("閒聊", "Chat")), ("meeting", T.Of("開會", "Meeting")));
        StyleChoice.Label = T.Of("談話方式", "How to talk");
        StyleChoice.Chosen += style => Ask("setStyle", new { room = Room, style });
        HandRaiseBox.Content = Small(T.Of("舉手模式", "Hand raising"));
        HostPickBox.Content = Small(T.Of("舉手後由我點名", "I pick who speaks"));
        ResumeButton.Content = T.Of("繼續聊", "Continue");
        MinutesButton.Content = T.Of("整理會議紀要", "Write minutes");
        PresentText.Text = T.Of("在場", "Present");
    }

    static TextBlock Small(string text) => new() { Text = text, FontSize = 12 };

    public void Show(LoungeState now)
    {
        state = now;
        var (room, idle) = (now.Room, !now.IsRunning);
        TopicText.Text = room?.Title ?? T.Of("討論室", "Discussion");
        AutomationProperties.SetName(TopicButton, T.Of($"話題：{TopicText.Text}", $"Topic: {TopicText.Text}"));
        TopicButton.IsEnabled = idle;
        NewTopicButton.IsEnabled = now.CanSave && idle && !now.IsLive;
        MoreButton.IsEnabled = idle && !now.IsLive && now.Shared.Total > 0;
        CompressItem.IsEnabled = ExportItem.IsEnabled = now.CanSave;
        ClearItem.IsEnabled = now.CanEdit;

        var isMeeting = room is { IsMeeting: true };
        StyleChoice.Show(room?.Style ?? "chat");
        StyleChoice.IsEnabled = idle && !now.IsLive && now.CanEdit && room is not null;
        MeetingOptions.Visibility = When(isMeeting);
        HandRaiseBox.IsChecked = room?.HandRaise ?? false;
        HostPickBox.IsChecked = room?.HostPick ?? false;
        HandRaiseBox.IsEnabled = now.CanEdit;
        HostPickBox.IsEnabled = now.CanEdit && room is { HandRaise: true };
        StyleNote.Text = isMeeting ? T.Of("每人依序回答一次，然後等你；結束時整理會議紀要。", "Each member answers once in turn, then waits; finish with minutes.")
            : T.Of("成員自由接話，聊到自然告一段落就停；你隨時可以插話。", "Members chat freely until it winds down; jump in anytime.");

        Activity.Visibility = When(now.Activity is not null);
        ActivityText.Text = now.Activity ?? "";
        ShowStatus(room, idle);

        present.Show([.. now.Members.Where(member => member.IsEnabled).Select(member => member.Look.Id)],
            (id, box) => box.Show(station.Art, now.Member(id)!, idle && now.CanEdit && room is not null));
        SharedText.Text = $"{now.Shared.Included} / {now.Shared.Total} " + T.Of("則共用紀錄", "shared entries");
        OmittedText.Visibility = When(now.Shared.Omitted > 0);
        OmittedText.Text = T.Of($"較早 {now.Shared.Omitted} 則未傳送", $"{now.Shared.Omitted} older omitted");
    }

    void ShowStatus(LoungeRoom? room, bool idle)
    {
        Status.Visibility = When(room is not null && (room.Phase != "idle" || room.Reason is not null || room.HasMeeting));
        if (room is null) return;
        PhaseText.Text = room.Phase switch
        {
            "talking" => T.Of("討論中", "Talking"),
            "raising" => T.Of("大家正在舉手", "Raising hands"),
            "awaitingHost" => T.Of("等你點名", "Your pick"),
            "closing" => T.Of("有人提議先聊到這裡", "Someone suggested wrapping up"),
            "summarizing" => T.Of("正在整理會議紀要", "Writing minutes"),
            "waitingUser" => T.Of("等你說話", "Waiting for you"),
            "paused" => T.Of("已暫停", "Paused"),
            _ => T.Of("本次討論已結束", "Ended"),
        };
        ReasonText.Text = room.Reason ?? "";
        ToolTipService.SetToolTip(ReasonText, room.Reason);
        ResumeButton.Visibility = When(room.Phase == "paused" && idle);
        MinutesButton.Visibility = When(room.HasMeeting && idle);
        ResumeButton.IsEnabled = MinutesButton.IsEnabled = state.CanSave;
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;

    /// <summary>What was refused goes back to what is true.</summary>
    async void Ask(string call, object with) { if (!await station.Do("lounge." + call, with)) Show(state); }

    // Topics

    void FillTopics()
    {
        TopicMenu.Items.Clear();
        foreach (var topic in state.Topics)
        {
            var isHere = topic.Id == state.Room?.Id;
            var item = Item(topic.Title, isHere ? "\uE73E" : "\uE8BD", () => Ask("open", new { room = topic.Id }));
            if (isHere) AutomationProperties.SetName(item, T.Of($"目前話題：{topic.Title}", $"Current topic: {topic.Title}"));
            TopicMenu.Items.Add(item);
        }
        TopicMenu.Items.Add(new MenuFlyoutSeparator());
        TopicMenu.Items.Add(Item(T.Of("新對話室", "New room"), "\uE710", () => NewTopic(true), NewTopicButton.IsEnabled));
    }

    void FillMinutes()
    {
        MinutesMenu.Items.Clear();
        foreach (var member in state.Present)
            MinutesMenu.Items.Add(Item(T.Of($"請 {member.Look.Name} 整理", $"Ask {member.Look.Name}"), null, () => Ask("writeMinutes", new { room = Room, agent = member.Look.Id })));
    }

    static MenuFlyoutItem Item(string text, string? glyph, Action action, bool isEnabled = true)
    {
        var item = new MenuFlyoutItem { Text = text, IsEnabled = isEnabled };
        if (glyph is not null) item.Icon = new FontIcon { Glyph = glyph };
        item.Click += (_, _) => action();
        return item;
    }

    void NewTopic(bool carryOver) => Ask("newTopic", new { carryOver });
    void OnNewTopic(SplitButton sender, SplitButtonClickEventArgs args) => NewTopic(true);
    void OnCarryOver(object sender, RoutedEventArgs args) => NewTopic(true);
    void OnStartFresh(object sender, RoutedEventArgs args) => NewTopic(false);

    void OnCompress(object sender, RoutedEventArgs args) => Ask("compress", new { room = Room });

    async void OnExport(object sender, RoutedEventArgs args)
    {
        var room = Room;
        await NewFile.Save(this, state.Room?.Title ?? "AI Room", "Markdown", ".md", path => station.Do("lounge.export", new { room, path }));
    }

    async void OnClear(object sender, RoutedEventArgs args)
    {
        var room = Room;
        if (await Dialogs.Confirm(XamlRoot, T.Of("清空這個話題的所有訊息？", "Clear every message in this topic?"),
                T.Of("清空後無法復原。話題名稱和在場成員會留著。", "This cannot be undone. The topic's name and who is present stay."), T.Of("清空當前話題", "Clear this topic")))
            Ask("clear", new { room });
    }

    // How to talk

    void OnHandRaise(object sender, RoutedEventArgs args) => Ask("setOptions", new { room = Room, handRaise = HandRaiseBox.IsChecked == true });
    void OnHostPick(object sender, RoutedEventArgs args) => Ask("setOptions", new { room = Room, hostPick = HostPickBox.IsChecked == true });
    void OnResume(object sender, RoutedEventArgs args) => Ask("resume", new { room = Room });
}

/// <summary>A member with a tick: whether they take part in this topic.</summary>
public sealed partial class PresenceBox : UserControl
{
    readonly CheckBox box = new() { MinWidth = 0, Padding = new Thickness(6, 0, 0, 0), VerticalContentAlignment = VerticalAlignment.Center };
    readonly StudioAvatar face = new();
    readonly TextBlock name = new() { FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
    LoungeMember? shown;

    public PresenceBox(Action<bool> changed)
    {
        IsTabStop = false;
        AutomationProperties.SetAccessibilityView(face, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        box.Content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { face, name } };
        box.Click += (_, _) => changed(box.IsChecked == true);
        Content = box;
    }

    public void Show(ArtStore art, LoungeMember member, bool canChange, string? label = null)
    {
        if (member.Look != shown?.Look || member.IsBusy != shown.IsBusy) face.Set(art, member.Look, 26, member.IsBusy);
        shown = member;
        name.Text = member.Look.Name;
        AutomationProperties.SetName(box, label ?? T.Of($"{member.Look.Name} 在場", $"{member.Look.Name} is present"));
        box.IsChecked = member.IsPresent;
        box.IsEnabled = canChange;
        // The picture in a switched-off box stays bright, so the row says less than its tick.
        face.Opacity = canChange || member.IsPresent ? 1 : 0.5;
    }
}
