using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Schedules;

/// <summary>A new schedule, or one being changed. What the core does not take stays in the form.</summary>
public sealed partial class ScheduleForm : UserControl
{
    Workstation station = null!;
    IReadOnlyList<ScheduleMember> members = [];
    bool isSaving;

    public ScheduleForm() => InitializeComponent();

    /// <summary>The schedule being changed; null for a new one.</summary>
    public Guid? Editing { get; private set; }

    public void Open(Workstation station)
    {
        this.station = station;
        Label(NameLabel, NameBox, T.Of("排程名稱", "Task name"));
        Label(ActionLabel, null, T.Of("類型", "Action"));
        ActionChoice.Label = ActionLabel.Text;
        ActionChoice.Offer(("reminder", T.Of("提醒", "Reminder")), ("roomMessage", T.Of("讓 AI 在聊天室回應", "AI room message")));
        Label(TextLabel, TextBox, T.Of("內容或提示詞", "Message or prompt"));
        Label(KindLabel, null, T.Of("觸發方式", "Trigger"));
        KindChoice.Label = KindLabel.Text;
        KindChoice.Offer(("daily", T.Of("每天", "Daily")), ("once", T.Of("一次", "Once")), ("interval", T.Of("固定間隔", "Interval")));
        Label(TimeLabel, TimeBox, T.Of("時間", "At"));
        AutomationProperties.SetName(DateBox, T.Of("日期", "Date"));
        EveryText.Text = T.Of("每", "Every");
        MinutesText.Text = T.Of("分鐘", "min");
        AutomationProperties.SetName(IntervalBox, T.Of("間隔幾分鐘", "Minutes between runs"));
        Label(TargetLabel, TargetBox, T.Of("回覆成員", "Responder"));
        NoteText.Text = T.Of("「讓 AI 在聊天室回應」會送到建立時所在的茶歇室話題，並使用成員額度。", "AI room messages go to the lounge topic open when the schedule is made, and use member quota.");
        CancelButton.Content = T.Of("取消編輯", "Cancel");
        ActionChoice.Chosen += _ => ShowParts();
        KindChoice.Chosen += _ => ShowParts();
        ActionChoice.Show("reminder");
        TimeBox.SelectedTime = new TimeSpan(12, 0, 0);
        IntervalBox.Value = 60;
        Reset();
    }

    static void Label(TextBlock label, Control? field, string words)
    {
        label.Text = words;
        if (field is not null) AutomationProperties.SetName(field, words);
    }

    /// <summary>Who can answer, and how far apart runs may be.</summary>
    public void Show(IReadOnlyList<ScheduleMember> members, IntervalRange range)
    {
        (IntervalBox.Minimum, IntervalBox.Maximum) = (range.Least, range.Most);
        if (members.SequenceEqual(this.members) && TargetBox.Items.Count > 0) return;
        var chosen = Target;
        this.members = members;
        TargetBox.Items.Clear();
        TargetBox.Items.Add(new ComboBoxItem { Content = T.Of("所有在場成員", "All present") });
        foreach (var member in members) TargetBox.Items.Add(new ComboBoxItem { Content = member.Name, Tag = member.Id });
        Target = chosen;
    }

    string? Target
    {
        get => (TargetBox.SelectedItem as ComboBoxItem)?.Tag as string;
        set => TargetBox.SelectedItem = TargetBox.Items.Cast<ComboBoxItem>().FirstOrDefault(item => (string?)item.Tag == value) ?? TargetBox.Items.FirstOrDefault();
    }

    public void Edit(ScheduleItem item)
    {
        Editing = item.Id;
        (NameBox.Text, TextBox.Text) = (item.Name, item.Text);
        ActionChoice.Show(item.Action);
        KindChoice.Show(item.Kind);
        SetOnce(item.OnceAt?.ToLocalTime() ?? DateTimeOffset.Now.AddHours(1));
        if (item.Kind != "once") TimeBox.SelectedTime = new TimeSpan(item.Hour, item.Minute, 0);
        IntervalBox.Value = item.IntervalMinutes;
        Target = item.Target;
        ShowParts();
    }

    public void TakeKeyboard()
    {
        StartBringIntoView();
        NameBox.Focus(FocusState.Programmatic);
        NameBox.Select(NameBox.Text.Length, 0);
    }

    /// <summary>The next one starts empty, at the same time and for the same members.</summary>
    public void Reset()
    {
        Editing = null;
        (NameBox.Text, TextBox.Text) = ("", "");
        KindChoice.Show("daily");
        DateBox.Date = DateTimeOffset.Now.AddHours(1);
        ShowParts();
    }

    void SetOnce(DateTimeOffset at) => (DateBox.Date, TimeBox.SelectedTime) = (at, new TimeSpan(at.Hour, at.Minute, 0));

    void ShowParts()
    {
        var (kind, isMessage) = (KindChoice.Choice, ActionChoice.Choice == "roomMessage");
        TitleText.Text = Editing is null ? T.Of("建立排程", "New schedule") : T.Of("編輯排程", "Edit schedule");
        SaveButton.Content = Editing is null ? T.Of("建立排程", "Add schedule") : T.Of("儲存修改", "Save");
        CancelButton.Visibility = When(Editing is not null);
        DateBox.Visibility = When(kind == "once");
        DateBox.MinDate = DateTimeOffset.Now.Date;
        TimeBox.Visibility = When(kind != "interval");
        IntervalPart.Visibility = When(kind == "interval");
        TargetLabel.Visibility = TargetBox.Visibility = NoteText.Visibility = When(isMessage);
        ShowSave();
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;

    void ShowSave() => SaveButton.IsEnabled = NameBox.Text.Length > 0 && TextBox.Text.Length > 0 && !isSaving;

    void OnTyped(object sender, TextChangedEventArgs args) => ShowSave();
    void OnCancel(object sender, RoutedEventArgs args) => Reset();

    async void OnSave(object sender, RoutedEventArgs args)
    {
        isSaving = true;
        ShowSave();
        var time = TimeBox.SelectedTime ?? TimeSpan.Zero;
        // Without a day there is no time to come, and the core says so.
        DateTimeOffset? onceAt = KindChoice.Choice == "once" && DateBox.Date is { } day ? new DateTimeOffset(day.ToLocalTime().Date + time) : null;
        var isSaved = await station.Do("schedules.save", new
        {
            id = Editing, name = NameBox.Text, text = TextBox.Text.Replace("\r\n", "\n").Replace('\r', '\n'), action = ActionChoice.Choice, kind = KindChoice.Choice,
            hour = time.Hours, minute = time.Minutes, onceAt, intervalMinutes = double.IsNaN(IntervalBox.Value) ? 0 : (int)IntervalBox.Value, target = Target,
        });
        isSaving = false;
        if (isSaved) Reset(); else ShowSave();
    }
}
