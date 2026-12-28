using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Pages.Live;

public sealed partial class CharacterSetup : UserControl
{
    readonly StageActions actions;
    readonly string agent;
    readonly StageChoice voice;
    readonly StageChoice model;
    readonly Dictionary<string, (string Label, StageChoice Choice)> emotions = [];
    readonly DispatcherTimer settle = new() { Interval = TimeSpan.FromMilliseconds(280) };
    HostLook? current;
    bool rendering;
    bool composing;
    bool mouthEdited;
    bool rateEdited;
    bool pitchEdited;
    int committing;

    internal CharacterSetup(StageActions actions, string agent)
    {
        this.actions = actions;
        this.agent = agent;
        InitializeComponent();
        voice = new(Voice, id => _ = actions.Change("stage.character", new { agent, voice = id }));
        model = new(Model, id => _ = actions.Change("stage.model", new { agent, id }));
        RehearseLabel.Text = T.Of("試演", "Rehearse");
        Script.PlaceholderText = T.Of("試演台詞（留空使用預設台詞）", "Rehearsal script (leave blank for a sample)");
        VoiceLabel.Text = T.Of("聲音", "Voice");
        RateLabel.Text = T.Of("語速", "Rate");
        PitchLabel.Text = T.Of("音高", "Pitch");
        Avatar.Content = T.Of("使用獨立形象", "Use a separate avatar");
        PortLabel.Text = T.Of("VTS 連接埠", "VTS port");
        Forget.Content = T.Of("忘記授權", "Forget approval");
        Refresh.Content = T.Of("重新讀取", "Refresh");
        ModelLabel.Text = T.Of("模型", "Model");
        Rig.Content = T.Of("由 AI 控制頭部、眼神與動作", "Let AI control head, eyes and gestures");
        MouthLabel.Text = T.Of("嘴型參數", "Mouth parameter");
        KeysTitle.Text = T.Of("表情熱鍵", "Expression hotkeys");
        Match.Content = T.Of("自動配對", "Auto-match");
        AddEmotion("happy", T.Of("開心", "Happy"));
        AddEmotion("excited", T.Of("興奮", "Excited"));
        AddEmotion("thinking", T.Of("思考", "Thinking"));
        AddEmotion("surprised", T.Of("驚訝", "Surprised"));
        AddEmotion("sad", T.Of("傷心", "Sad"));
        AddEmotion("angry", T.Of("生氣", "Angry"));
        AddEmotion("shy", T.Of("害羞", "Shy"));
        Port.ValueChanged += OnPort;
        Rate.ValueChanged += (_, _) => Tuned(Rate);
        Pitch.ValueChanged += (_, _) => Tuned(Pitch);
        Mouth.TextCompositionStarted += (_, _) => composing = true;
        Mouth.TextCompositionEnded += (_, _) => { composing = false; TypedMouth(); };
        Mouth.TextChanging += (_, _) => TypedMouth();
        Mouth.LostFocus += (_, _) => SaveTuning();
        settle.Tick += (_, _) => SaveTuning();
        Unloaded += (_, _) => SaveTuning();
    }

    void AddEmotion(string key, string label)
    {
        var selector = new ComboBox { HorizontalAlignment = HorizontalAlignment.Stretch };
        var heading = new TextBlock { Text = label, Style = (Style)Application.Current.Resources["StudioCaption"] };
        Bindings.Children.Add(new StackPanel { Spacing = 4, Children = { heading, selector } });
        emotions[key] = (label, new StageChoice(selector, id => _ = actions.Change("stage.hotkey", new { agent, emotion = key, id })));
    }

    internal void Update(LiveState state, HostLook member)
    {
        rendering = true;
        var name = member.Look.Name;
        var stage = state.Stage;
        var enabled = actions.Editable && !member.Busy;
        var avatar = enabled && stage.Vts && member.Avatar;
        var connected = member.Connection == "connected";
        var duplicates = state.Enabled.Any(m => m.Look.Id != agent && m.Avatar && m.Port == member.Port);
        if (current?.Look != member.Look)
        {
            Face.Set(actions.Station.Art, member.Look, 36, showsStatus: false);
            HostName.Text = name;
            var tint = StudioColors.ParseHex(member.Look.Color);
            if (tint != default) Ribbon.Background = new SolidColorBrush(tint);
            Label(Rehearse, RehearseLabel.Text);
            Label(Script, T.Of("試演台詞", "Rehearsal script"));
            Label(Rate, RateLabel.Text);
            Label(Pitch, PitchLabel.Text);
            Label(Avatar, Avatar.Content.ToString()!);
            Label(Port, PortLabel.Text);
            Label(Forget, Forget.Content.ToString()!);
            Label(Refresh, Refresh.Content.ToString()!);
            Label(Rig, Rig.Content.ToString()!);
            Label(Mouth, MouthLabel.Text);
            Label(Match, Match.Content.ToString()!);
        }
        if (current?.Model != member.Model || !connected) MatchResult.Text = "";
        current = member;
        MemberState.Text = member.Note ?? (member.Participating ? T.Of("本場主持", "Hosting this show") : T.Of("未加入本場", "Not hosting"));
        Rehearse.IsEnabled = enabled && (stage.Speech || stage.Vts && member.Avatar && connected);
        Script.IsEnabled = enabled;
        voice.Show($"{name} · {VoiceLabel.Text}", T.Of("系統預設", "System default"), member.Voice,
            state.Voices.Select(v => new StudioOption(v.Id, $"{v.Name} · {v.Language}")), enabled && stage.Speech);
        if (!rateEdited && committing == 0 && Rate.Value != member.Rate) Rate.Value = member.Rate;
        if (!pitchEdited && committing == 0 && Pitch.Value != member.Pitch) Pitch.Value = member.Pitch;
        ShowValues();
        Rate.IsEnabled = Pitch.IsEnabled = enabled && stage.Speech;
        Avatar.IsChecked = member.Avatar;
        Avatar.IsEnabled = enabled;
        Port.IsEnabled = enabled && member.Avatar;
        if (Port.Value != member.Port) Port.Value = member.Port;
        var disconnect = connected || member.Connection == "reconnecting";
        ConnectButton.Content = disconnect ? T.Of("中斷連線", "Disconnect") : T.Of("連線", "Connect");
        ConnectButton.IsEnabled = disconnect ? actions.CanDisconnect : avatar && !duplicates;
        Label(ConnectButton, ConnectButton.Content.ToString()!);
        Link.Text = member.Connection switch
        {
            "connected" => string.IsNullOrEmpty(member.Detail) ? T.Of("已連線", "Connected") : T.Of($"已連線 · {member.Detail}", $"Connected · {member.Detail}"),
            "reconnecting" => T.Of($"重新連線中 · 第 {member.Detail} 次", $"Reconnecting · {member.Detail}"),
            "connecting" => T.Of("連線中", "Connecting"),
            "failed" => T.Of("連線失敗", "Connection failed"),
            _ => T.Of("未連線", "Disconnected")
        };
        Link.Tone = member.Connection switch
        {
            "connected" => StudioTone.Moss,
            "reconnecting" or "connecting" => StudioTone.Amber,
            "failed" => StudioTone.Warning,
            _ => StudioTone.Neutral
        };
        Forget.Visibility = member.HasToken ? Visibility.Visible : Visibility.Collapsed;
        Forget.IsEnabled = enabled;
        StudioPanel.Notice(Warning, stage.Vts && duplicates && member.Avatar
            ? T.Of("這個連接埠已有其他形象使用。", "Another avatar uses this port.")
            : member.Connection == "failed" ? member.Detail : null);
        Shape.Visibility = member.Avatar ? Visibility.Visible : Visibility.Collapsed;
        model.Show($"{name} · {ModelLabel.Text}", T.Of("沿用目前的模型", "Keep current model"),
                   member.Model, member.Models, avatar && connected, member.ModelName);
        Refresh.IsEnabled = avatar && connected;
        Rig.IsChecked = member.Rig;
        Rig.IsEnabled = enabled && member.Avatar;
        Mouth.IsEnabled = enabled && member.Avatar;
        if (!composing && !mouthEdited && committing == 0 && Mouth.Text != member.Mouth) Mouth.Text = member.Mouth;
        StudioPanel.Notice(Diagnostics, member.Diagnostic);
        Match.IsEnabled = avatar && connected && member.Hotkeys.Length != 0;
        foreach (var (emotion, row) in emotions)
        {
            row.Choice.Show($"{name} · {row.Label}", T.Of("不指定", "None"),
                member.Mapping.GetValueOrDefault(emotion, ""), member.Hotkeys, avatar && connected);
        }
        rendering = false;

        void Label(DependencyObject element, string text) => AutomationProperties.SetName(element, $"{name} · {text}");
    }

    void ShowValues()
    {
        RateValue.Text = Rate.Value.ToString("0.00");
        PitchValue.Text = Pitch.Value.ToString("0.00");
    }

    void Tuned(Slider slider)
    {
        if (rendering || current is null || !slider.IsEnabled) return;
        if (slider == Rate) rateEdited = true;
        else pitchEdited = true;
        ShowValues();
        ScheduleSave();
    }

    void TypedMouth()
    {
        if (rendering || current is null || composing || !Mouth.IsEnabled) return;
        mouthEdited = true;
        ScheduleSave();
    }

    void ScheduleSave()
    {
        settle.Stop();
        settle.Start();
    }

    internal void SaveTuning()
    {
        settle.Stop();
        if (current is null || (!rateEdited && !pitchEdited && !mouthEdited)) return;
        var edit = new Dictionary<string, object> { ["agent"] = agent };
        if (rateEdited) edit["rate"] = Rate.Value;
        if (pitchEdited) edit["pitch"] = Pitch.Value;
        if (mouthEdited && !composing)
        {
            edit["mouth"] = Mouth.Text;
            mouthEdited = false;
        }
        rateEdited = pitchEdited = false;
        if (edit.Count > 1) _ = WriteTuning(edit);
    }

    async Task WriteTuning(Dictionary<string, object> change)
    {
        committing++;
        try { await actions.Tune(change); }
        finally { committing--; }
    }

    void OnPort(NumberBox input, NumberBoxValueChangedEventArgs args)
    {
        if (rendering || current is null || !input.IsEnabled || args.NewValue == current.Port) return;
        if (!double.IsFinite(args.NewValue) || args.NewValue != Math.Truncate(args.NewValue))
        {
            input.Value = current.Port;
            return;
        }
        _ = actions.Change("stage.character", new { agent, port = (int)args.NewValue });
    }

    void OnAvatar(object sender, RoutedEventArgs args) => _ = actions.Change("stage.character", new { agent, avatar = Avatar.IsChecked == true });
    void OnRig(object sender, RoutedEventArgs args) => _ = actions.Change("stage.character", new { agent, rig = Rig.IsChecked == true });
    void OnRefresh(object sender, RoutedEventArgs args) => _ = actions.Change("stage.refresh", new { agent });

    async void OnRehearse(object sender, RoutedEventArgs args)
    {
        SaveTuning();
        await actions.Flush();
        if (IsLoaded && Rehearse.IsEnabled) await actions.Change("stage.rehearse", new { agent, script = Script.Text });
    }

    void OnConnect(object sender, RoutedEventArgs args)
    {
        if (current?.Connection is "connected" or "reconnecting") _ = actions.Disconnect("stage.disconnect", new { agent });
        else _ = actions.Change("stage.connect", new { agent });
    }

    async void OnForget(object sender, RoutedEventArgs args)
    {
        if (current is not { HasToken: true } before) return;
        if (await Dialogs.Confirm(XamlRoot, T.Of("忘記這個形象的授權？", "Forget this avatar’s approval?"),
            T.Of($"下次連接 {before.Look.Name} 時，需要在 VTube Studio 再次按 Allow。",
                 $"Approve the next connection for {before.Look.Name} in VTube Studio again."),
            T.Of("忘記授權", "Forget approval")) && IsLoaded && current.Port == before.Port && current.HasToken)
            await actions.Change("stage.forget", new { agent });
    }

    async void OnMatch(object sender, RoutedEventArgs args)
    {
        var count = await actions.Match(agent);
        if (IsLoaded) MatchResult.Text = count is null ? "" : T.Of($"已配對 {count} 個表情", $"Matched {count} expressions");
    }
}
