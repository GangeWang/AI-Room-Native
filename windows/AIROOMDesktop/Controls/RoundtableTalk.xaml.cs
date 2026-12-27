using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;

namespace AIROOM.Desktop.Controls;

/// <summary>The deliberation: what was said, what the room waits for, and the owner's remarks.</summary>
public sealed partial class RoundtableTalk : UserControl
{
    Workstation station = null!;
    RoundtableDetail topic = null!;
    KeyedChildren<RoundtableSpeech> lines = null!;
    /// <summary>What was typed, per topic, until it is sent.</summary>
    readonly RoundtableDrafts drafts = new();
    Guid? drafting;

    public RoundtableTalk() => InitializeComponent();

    public event Action? CompareAsked;

    public void Start(Workstation workstation)
    {
        station = workstation;
        lines = new(Lines, _ => new RoundtableSpeech());
        Heading.Text = T.Of("審議討論", "Deliberation");
        CompareButton.Content = T.Of("下一步：比較並選擇候選", "Next: compare candidates");
        MinutesButton.Content = T.Of("整理會議紀要", "Write minutes");
        ResumeButton.Content = T.Of("繼續", "Continue");
        StopButton.Content = T.Of("停止", "Stop");
        SendButton.Content = T.Of("送出", "Send");
        Draft.PlaceholderText = T.Of("在審議中發言（每位成員會回答一次）", "Speak in the deliberation (each member answers once)");
        AutomationProperties.SetName(Draft, Draft.PlaceholderText);
    }

    public void Show(RoundtableDetail detail, IReadOnlyList<RoundtableSaid> said)
    {
        topic = detail;
        CompareButton.Visibility = When(topic.HasCandidates);
        MinutesButton.Visibility = When(topic.CanWriteMinutes is not null);
        MinutesButton.IsEnabled = topic.CanWriteMinutes == true;
        var lead = topic.MinutesBy.FirstOrDefault(one => one.Agent == topic.Lead)?.Name ?? "";
        ToolTipService.SetToolTip(MinutesButton, T.Of($"由匯總成員 {lead} 整理；按箭頭可改請其他成員", $"Written by the lead, {lead}; use the arrow to pick someone else"));
        MinutesMenu.Items.Clear();
        foreach (var member in topic.MinutesBy)
        {
            var item = new MenuFlyoutItem { Text = T.Of($"請 {member.Name} 整理", $"Ask {member.Name}") };
            item.Click += async (_, _) => await station.Do("roundtable.minutes", new { topic = topic.Id, agent = member.Agent });
            MinutesMenu.Items.Add(item);
        }

        var byId = said.ToDictionary(one => one.Id.ToString());
        lines.Show([.. said.Select(one => one.Id.ToString())], (id, row) =>
        {
            var one = byId[id];
            var minutes = one.IsMinutes ? new StudioBadge { Text = T.Of("會議紀要", "Minutes"), Tone = StudioTone.Amber, Glyph = "\uE8A5" } : null;
            var body = one.IsReaction ? T.Of("回應了 ", "reacted ") + one.Body : one.Body;
            row.Show(one, station.Art, one.Look, one.Speaker, body, minutes, one.IsWorking);
        });

        Paused.Visibility = When(topic.PausedReason is not null);
        PausedText.Text = topic.PausedReason is { Length: > 0 } reason ? reason : T.Of("審議已暫停", "Paused");
        ResumeButton.IsEnabled = topic.CanResume;

        Hands.Visibility = When(topic.Hands is not null);
        Hands.Children.Clear();
        if (topic.Hands is { } hands)
        {
            Hands.Children.Add(new TextBlock { Text = T.Of("有人舉手：", "Hands up: "), Style = (Style)Application.Current.Resources["StudioCaption"], VerticalAlignment = VerticalAlignment.Center });
            foreach (var hand in hands) Hands.Children.Add(Pick(T.Of($"請 {hand.Name} 補充", $"Let {hand.Name} add"), hand.Agent));
            Hands.Children.Add(Pick(T.Of("不用了", "No one"), null));
        }

        Composer.Visibility = When(topic.Status == "discussing");
        // Only for another topic: a change on the host arriving while the owner types must not undo a letter.
        if (drafting != topic.Id)
        {
            // Restoring a topic fires TextChanging but is not an edit.
            drafting = null;
            Draft.Text = drafts.Text(topic.Id);
            drafting = topic.Id;
        }
        StopButton.Visibility = When(topic.IsTalking);
        Sendable();
    }

    Button Pick(string words, string? agent)
    {
        var button = new Button { Content = words, Style = (Style)Application.Current.Resources["StudioSmallButton"], IsEnabled = topic.CanPickHand };
        button.Click += async (_, _) => await station.Do("roundtable.pickHand", new { topic = topic.Id, agent });
        return button;
    }

    void Sendable() => SendButton.IsEnabled = topic.CanSpeak && drafts.CanSend(topic.Id);

    // Not TextChanged, which comes later than the keystroke.
    void OnDraftChanged(TextBox sender, TextBoxTextChangingEventArgs args)
    {
        if (topic is null || drafting != topic.Id) return;
        drafts.Type(topic.Id, Draft.Text);
        Sendable();
    }

    void OnDraftKey(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key != Windows.System.VirtualKey.Enter) return;
        args.Handled = true;
        OnSend(sender, args);
    }

    async void OnSend(object sender, RoutedEventArgs args)
    {
        if (!SendButton.IsEnabled || !topic.CanSpeak || drafting != topic.Id || drafts.Begin(topic.Id) is not { } sent) return;
        SendButton.IsEnabled = false;
        var accepted = false;
        try
        {
            accepted = await station.Do("roundtable.say", new { topic = sent.Topic, text = sent.Text });
        }
        finally
        {
            if (drafts.Finish(sent, accepted) && drafting == sent.Topic) Draft.Text = "";
            Sendable();
        }
    }

    void OnCompare(object sender, RoutedEventArgs args) => CompareAsked?.Invoke();
    async void OnMinutes(SplitButton sender, SplitButtonClickEventArgs args) => await station.Do("roundtable.minutes", new { topic = topic.Id, agent = topic.Lead });
    async void OnResume(object sender, RoutedEventArgs args) => await station.Do("roundtable.resume", new { topic = topic.Id });
    async void OnStop(object sender, RoutedEventArgs args) => await station.Do("roundtable.stopTalking");

    static Visibility When(bool isShown) => isShown ? Visibility.Visible : Visibility.Collapsed;
}
