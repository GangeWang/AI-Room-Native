using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Live;

public sealed partial class StudioPanel : UserControl
{
    StageActions actions = null!;
    readonly KeyedChildren<CharacterSetup> people;
    bool requestedVoices;

    public StudioPanel()
    {
        InitializeComponent();
        people = new(People, id => new CharacterSetup(actions, id));
    }

    internal void Open(Workstation station)
    {
        actions = new StageActions(station);
        actions.Refresh += Render;
        Broadcast.Open(actions);
        Heading.Title = T.Of("直播舞台", "Live stage");
        Heading.Description = T.Of("替每位主持人選擇聲音和 Live2D 形象，開播前可以先試演。",
                                   "Choose a voice and a Live2D avatar for each host. Rehearse before going live.");
        Bodies.Content = T.Of("讓 agent 自己操控身體和聲音", "Let agents control their own voices and movements");
        BodiesHint.Text = T.Of("Claude Code 和 Codex 可以自行說話、控制表情與動作，會使用較多額度。其他成員由 AI Room 代演。",
                               "Claude Code and Codex can direct speech, expressions and gestures. This uses more quota. AI Room performs for other hosts.");
        Speech.Content = T.Of("語音（Windows 內建 TTS）", "Speech (Windows text-to-speech)");
        SpeechHint.Text = T.Of("依照成員設定朗讀台詞。關閉後保留文字和字幕。", "Read each host’s lines using their voice settings. Switch off to keep just text and captions.");
        Vts.Content = T.Of("連接 VTube Studio（Live2D）", "Connect to VTube Studio (Live2D)");
        VtsHint.Text = T.Of("每個形象需要一個獨立視窗和連接埠。請在每個視窗開啟「Start API」，首次連線時按 Allow。",
                            "Use a separate window and port for each avatar. Turn on Start API in each window and choose Allow on the first connection.");
        Launch.Content = T.Of("開啟 VTube Studio", "Open VTube Studio");
        VoiceState.Text = T.Of("語音", "Voice");
        CastLabel.Text = T.Of("主持人的聲音與形象", "Host voices and avatars");
        EndTest.Content = T.Of("停止試演", "Stop rehearsal");
        Privacy.Text = T.Of("連線只使用這台電腦的服務。OBS 密碼和 VTube Studio 授權保存在本機，不會傳給 AI 成員或放進跨機匯出檔。",
                             "Device connections stay on this computer. OBS and VTube Studio credentials stay out of prompts and portable exports.");
    }

    internal Task Flush()
    {
        foreach (var person in People.Children.OfType<CharacterSetup>()) person.SaveTuning();
        return actions.Flush();
    }
    internal void HideSecrets() => Broadcast.HideSecrets();

    internal void Update(LiveState state)
    {
        actions.Accept(state);
        if (!state.Stage.Speech || !state.Show.CanSave) requestedVoices = false;
        else if (!requestedVoices)
        {
            requestedVoices = true;
            _ = actions.Station.Do("stage.voices");
        }
    }

    void Render()
    {
        if (actions.Current is not { } now) return;
        var stage = now.Stage;
        var members = now.Enabled;
        var avatars = members.Where(m => m.Avatar).ToArray();
        var connected = avatars.Count(m => m.Connection == "connected");
        var duplicate = avatars.Select(m => m.Port).Distinct().Count() != avatars.Length;
        AirState.Text = now.Show.Active ? T.Of("直播中", "LIVE") : "OFF AIR";
        AirState.Tone = now.Show.Active ? StudioTone.Danger : StudioTone.Neutral;
        VoiceState.Tone = stage.Speech ? StudioTone.Moss : StudioTone.Neutral;
        AvatarState.Text = $"VTS {connected}/{avatars.Length}";
        AvatarState.Tone = connected > 0 ? StudioTone.Moss : StudioTone.Neutral;
        Preview.Text = stage.Subtitle.Length > 0 ? stage.Subtitle :
            now.Show.Active ? now.Show.Subtitle : stage.Rehearsing ? T.Of("正在試演…", "Rehearsing…") :
            T.Of("舞台待機中", "Stage ready");
        Bodies.IsChecked = stage.Bodies;
        Speech.IsChecked = stage.Speech;
        Vts.IsChecked = stage.Vts;
        Bodies.IsEnabled = actions.Editable && (stage.HasBody || stage.Bodies);
        Speech.IsEnabled = Vts.IsEnabled = actions.Editable;
        EndTest.Visibility = stage.Rehearsing ? Visibility.Visible : Visibility.Collapsed;
        Launch.IsEnabled = actions.Editable && stage.Vts && avatars.Length != 0 && !duplicate && !avatars.Any(m => m.Busy);
        LaunchState.Text = stage.Launch ?? (stage.Vts && duplicate
            ? T.Of("請給每個形象不同的連接埠。", "Each avatar needs a different port.") : "");
        Notice(Problem, !now.Show.CanSave ? T.Of("目前無法儲存，已暫停編輯和試演。", "Saving is unavailable. Editing and rehearsals are paused.")
            : stage.Warning ?? (!stage.HasBody && stage.Bodies ? T.Of("找不到身體工具，請檢查安裝內容。", "Body tool missing. Check your installation.") : ""));
        Notice(VoiceProblem, stage.SpeechProblem);
        Broadcast.Update(now);
        var cast = members.ToDictionary(m => m.Look.Id);
        people.Show([.. cast.Keys], (agent, panel) => panel.Update(now, cast[agent]));
    }

    internal static void Notice(TextBlock label, string? text)
    {
        label.Text = text ?? "";
        label.Visibility = string.IsNullOrWhiteSpace(text) ? Visibility.Collapsed : Visibility.Visible;
    }

    void OnSetting(object sender, RoutedEventArgs args)
    {
        if (!actions.Editable) return;
        object change = ReferenceEquals(sender, Bodies) ? new { bodies = Bodies.IsChecked == true } :
                        ReferenceEquals(sender, Speech) ? new { speech = Speech.IsChecked == true } : new { vts = Vts.IsChecked == true };
        _ = actions.Change("stage.set", change);
    }

    void OnLaunch(object sender, RoutedEventArgs args) => _ = actions.Change("stage.launch");

    void OnEndTest(object sender, RoutedEventArgs args)
    {
        if (actions.Current?.Stage.Rehearsing == true) _ = actions.Station.Do("stage.stopRehearsal");
    }
}
