using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Pages.Lounge;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Live;

public sealed partial class ShowHeader : UserControl
{
    readonly KeyedChildren<PresenceBox> hosts;
    readonly LiveEdits edits = new();
    Workstation station = null!;
    LiveState? state;
    SavedText topic = null!;
    bool showing;
    bool acting;
    int paceChanges;

    public ShowHeader()
    {
        InitializeComponent();
        hosts = new(Hosts, id => new PresenceBox(included => ChangeHost(id, included)));
    }

    internal void Open(Workstation workstation)
    {
        station = workstation;
        StartLabel.Text = T.Of("開始直播", "Start show");
        StopLabel.Text = T.Of("停止直播", "Stop show");
        AutomationProperties.SetName(Start, StartLabel.Text);
        AutomationProperties.SetName(Stop, StopLabel.Text);
        HostsLabel.Text = T.Of("主持", "Hosts");
        PaceLabel.Text = T.Of("節奏", "Pace");
        DelayLabel.Text = T.Of("間隔", "Wait");
        TurnsLabel.Text = T.Of("最多", "Up to");
        MinutesLabel.Text = T.Of("最長", "Up to");
        DelayUnit.Text = T.Of("秒", "sec");
        TurnsUnit.Text = T.Of("輪", "turns");
        MinutesUnit.Text = T.Of("分鐘", "min");
        AutomationProperties.SetName(Delay, T.Of("發言間隔秒數", "Delay in seconds"));
        AutomationProperties.SetName(Turns, T.Of("最多輪數", "Maximum turns"));
        AutomationProperties.SetName(Minutes, T.Of("最長直播分鐘數", "Maximum duration in minutes"));
        foreach (var input in new[] { Delay, Turns, Minutes }) input.ValueChanged += ChangePace;
        Topic.PlaceholderText = T.Of("今天想聊什麼？", "What would you like to talk about?");
        AutomationProperties.SetName(Topic, T.Of("直播主題", "Show topic"));
        topic = new SavedText(Topic, text => edits.Track(station.Ask<string>("live.topic", new { text })));
        Topic.TextChanging += (_, _) => Buttons();
        edits.Changed += Buttons;
    }

    internal Task Flush() => edits.Flush();
    internal void Compact(bool compact) => Guide.Visibility = compact ? Visibility.Collapsed : Visibility.Visible;

    internal void Update(LiveState now)
    {
        state = now;
        showing = true;
        var show = now.Show;
        Status.Text = show.Active
            ? show.Completed == 0 ? T.Of("直播中", "LIVE") : T.Of($"直播中 · 第 {show.Completed} 輪", $"LIVE · Turn {show.Completed}")
            : "OFF AIR";
        Status.Tone = show.Active ? StudioTone.Danger : StudioTone.Neutral;
        topic.Show(show.Topic);
        Topic.IsEnabled = show.CanEdit;
        var members = now.Enabled.ToDictionary(item => item.Look.Id);
        hosts.Show([.. members.Keys], (id, control) =>
        {
            var member = members[id];
            control.Show(station.Art, new LoungeMember(member.Look, member.Busy, true, member.Participating),
                show.CanEdit, T.Of($"由 {member.Look.Name} 主持", $"{member.Look.Name} as host"));
        });
        if (paceChanges == 0)
        {
            if (Delay.Value != show.Delay) Delay.Value = show.Delay;
            if (Turns.Value != show.Turns) Turns.Value = show.Turns;
            if (Minutes.Value != show.Minutes) Minutes.Value = show.Minutes;
        }
        Delay.IsEnabled = Turns.IsEnabled = Minutes.IsEnabled = show.CanEdit;
        Check.Update(station, now);
        Problem.Text = !show.CanSave
            ? T.Of("目前無法儲存。請先解決儲存問題，再變更設定或開始直播。", "Resolve the save problem before editing or starting a show.")
            : show.DuplicatePort ? T.Of("主持人共用了相同的 VTube Studio 連接埠，請在舞台設定分開指定。",
                                          "Set a different VTube Studio port for each host in Stage settings.")
            : show.RoomBusy ? T.Of("等茶歇室結束後，就能開始直播。", "Wait for the lounge to finish before starting.")
            : show.Active && now.Obs.Warning is { } warning ? warning : "";
        Problem.Visibility = Problem.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        Guide.Text = StageGuide(now);
        showing = false;
        Buttons();
    }

    static string StageGuide(LiveState now)
    {
        var stage = now.Stage;
        string mode = (stage.Speech, stage.Vts) switch
        {
            (true, true) => T.Of("台詞會唸出並帶動 VTube Studio 的角色，唸完才輪到下一位。", "Hosts take turns speaking and driving their VTube Studio avatars."),
            (true, false) => T.Of("台詞會依序唸出，聲音可在舞台設定調整。", "Hosts take turns speaking. Choose voices in Stage settings."),
            (false, true) => T.Of("VTube Studio 已啟用，語音已關閉。", "VTube Studio is enabled. Speech is off."),
            _ => T.Of("目前只輸出文字。可在舞台設定開啟語音與 VTube Studio。", "Text only. Turn on speech and VTube Studio in Stage settings."),
        };
        string output = now.Obs.Enabled ? SceneChange(now.Obs) + (T.English ? " " : "") : "";
        return mode + (T.English ? " " : "") + output +
               T.Of("對話會傳給主持成員的 AI 供應商。", "The conversation goes to the hosts’ AI providers.");
    }

    // OBS selects the program scene even when AI Room starts no outputs.
    static string SceneChange(BroadcastStatus obs) => obs.Output == "none"
        ? T.Of("開播時會請 OBS 切到「AI Room 直播」，不會啟動或停止錄影、串流。",
               "OBS will switch to “AI Room 直播”. It will not start or stop recording or streaming.")
        : T.Of($"開播時會請 OBS 切到「AI Room 直播」並{obs.OutputName}。",
               $"OBS will switch to “AI Room 直播” and {obs.OutputName.ToLowerInvariant()}.");

    static Task<bool> ConfirmSceneChange(XamlRoot root, string topic, BroadcastStatus obs)
    {
        string risk = T.Of("如果 OBS 正在錄影或串流，畫面也會跟著切換。請先確認畫面、收音及輸出目的地。",
                           "If OBS is already recording or streaming, the scene will change there too. Check the picture, audio and destination.");
        return Dialogs.Confirm(root,
            T.Of("確認切換 OBS 場景並開播", "Switch OBS scene and start show?"),
            T.Of($"要開始「{topic}」嗎？", $"Start “{topic}”? ") + SceneChange(obs) + "\n\n" + risk,
            T.Of("確認開播", "Start show"));
    }

    void Buttons()
    {
        if (state is null) return;
        var show = state.Show;
        Start.Visibility = show.Active ? Visibility.Collapsed : Visibility.Visible;
        Stop.Visibility = show.Active ? Visibility.Visible : Visibility.Collapsed;
        Stop.IsEnabled = show.Active && !acting;
        Start.IsEnabled = show.CanStart && !show.Active && !acting && !edits.Pending && Topic.Text == show.Topic;
    }

    async void ChangeHost(string agent, bool included)
    {
        if (showing || state?.Show.CanEdit != true) return;
        if (!await edits.Track(station.Do("live.host", new { agent, included })) && state is not null) Update(state);
    }

    async void ChangePace(NumberBox input, NumberBoxValueChangedEventArgs args)
    {
        if (showing || state is not { Show.CanEdit: true } current) return;
        if (!double.IsFinite(args.NewValue)) { Update(current); return; }
        var whole = Math.Round(args.NewValue);
        if (args.NewValue != whole) { input.Value = whole; return; }
        paceChanges++;
        try
        {
            await edits.Track(station.Do("live.pace", new
            {
                delay = (int)Delay.Value, turns = (int)Turns.Value, minutes = (int)Minutes.Value
            }));
        }
        finally
        {
            if (--paceChanges == 0 && state is not null) Update(state);
        }
    }

    async void OnStart(object sender, RoutedEventArgs args)
    {
        if (acting || !Start.IsEnabled || state is not { Show.CanStart: true } current) return;
        acting = true;
        Buttons();
        try
        {
            var show = current.Show;
            var obs = current.Obs;
            var output = obs.Enabled ? obs.Output : "none";
            if (obs.Enabled && !await ConfirmSceneChange(XamlRoot, show.Topic, obs)) return;
            if (!IsLoaded || state?.Show.CanStart != true || edits.Pending || Topic.Text != show.Topic) return;
            // The host checks every confirmed field again, including a change while the dialog was open.
            await station.Do("live.start", new
            {
                run = show.Run, topic = show.Topic, hosts = show.Hosts, output, port = obs.Enabled ? (int?)obs.Port : null
            });
        }
        finally { acting = false; Buttons(); }
    }

    async void OnStop(object sender, RoutedEventArgs args)
    {
        if (acting || state is not { Show.Active: true } current) return;
        acting = true;
        Buttons();
        try { await station.Do("live.stop", new { run = current.Show.Run }); }
        finally { acting = false; Buttons(); }
    }
}
