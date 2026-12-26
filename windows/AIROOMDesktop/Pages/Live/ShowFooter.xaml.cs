using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Input;
using System.Runtime.CompilerServices;
using Windows.System;
using Source = AIROOM.Desktop.Pages.Live.LiveDraft.Source;

namespace AIROOM.Desktop.Pages.Live;

public sealed partial class ShowFooter : UserControl
{
    static readonly ConditionalWeakTable<Workstation, LiveDraft> Drafts = new();
    readonly HashSet<TextBox> composing = [];
    Workstation station = null!;
    LiveDraft draft = null!;
    ShowStatus? show;
    Action goToEnd = null!;
    bool loading;

    public ShowFooter() => InitializeComponent();

    internal void Open(Workstation workstation, Action goToEnd)
    {
        station = workstation;
        this.goToEnd = goToEnd;
        draft = Drafts.GetValue(station, _ => new LiveDraft());
        draft.Changed += RefreshDraft;
        OffAir.Text = T.Of("開播後可以在這裡插話和加入觀眾留言。一位 AI 可以獨自開台，多位會輪流接話。直播只在 App 開著時進行，每 12 輪產生一次摘要。",
                           "During a show, you can cut in and add viewer comments here. A single host can go solo. Multiple hosts take turns. Keep the app open. A summary is written every 12 turns.");
        SummaryHeader.Text = T.Of("直播摘要", "Show summary");
        SummaryHeader.Toggled += ShowSummary;
        CutInLabel.Text = T.Of("插話", "Cut in");
        Add.Content = T.Of("加入留言", "Add comment");
        Interjection.PlaceholderText = T.Of("給主持人一句提示，下一位接話時會看到", "Give the next host a cue");
        ViewerName.PlaceholderText = T.Of("觀眾", "Viewer");
        Comment.PlaceholderText = T.Of("加入一則觀眾留言", "Enter a viewer comment");
        AutomationProperties.SetName(Interjection, T.Of("主持人插話", "Host message"));
        AutomationProperties.SetName(CutIn, CutInLabel.Text);
        AutomationProperties.SetName(ViewerName, T.Of("觀眾暱稱", "Viewer name"));
        AutomationProperties.SetName(Comment, T.Of("觀眾留言", "Viewer comment"));
        ToolTipService.SetToolTip(CutIn, "Ctrl+Enter");
        ToolTipService.SetToolTip(Add, "Enter");
        foreach (var box in new[] { Interjection, ViewerName, Comment })
        {
            box.TextCompositionStarted += (_, _) => { composing.Add(box); Buttons(); };
            box.TextCompositionEnded += (_, _) => { composing.Remove(box); Edited(box); };
            box.TextChanging += (_, _) => Edited(box);
        }
        Interjection.PreviewKeyDown += SendKey;
        Comment.PreviewKeyDown += SendKey;
    }

    internal void Close() => draft.Changed -= RefreshDraft;

    internal void Update(LiveState state)
    {
        var next = state.Show;
        if (show?.Run != next.Run)
        {
            composing.Clear();
            SummaryHeader.IsOpen = false;
            ShowSummary();
        }
        show = next;
        draft.Bind(next.Run);
        OffAir.Visibility = next.Active ? Visibility.Collapsed : Visibility.Visible;
        OnAir.Visibility = next.Active ? Visibility.Visible : Visibility.Collapsed;
        var spoken = state.Stage.Speaking is not null ? state.Stage.Subtitle : next.Subtitle;
        var speaker = state.Stage.Speaking ?? next.Speaker;
        var name = speaker is null ? null : state.Cast.FirstOrDefault(m => m.Look.Id == speaker)?.Look.Name;
        SubtitlePanel.Visibility = string.IsNullOrEmpty(spoken) ? Visibility.Collapsed : Visibility.Visible;
        Subtitles.Text = name is null ? spoken : $"{name}　{spoken}";
        SummaryGroup.Visibility = string.IsNullOrWhiteSpace(next.Summary) ? Visibility.Collapsed : Visibility.Visible;
        Summary.Text = next.Summary;
        RefreshDraft();
    }

    internal void ExpandSummary()
    {
        SummaryHeader.IsOpen = true;
        ShowSummary();
    }

    void ShowSummary()
    {
        SummaryBody.Visibility = SummaryHeader.IsOpen ? Visibility.Visible : Visibility.Collapsed;
        if (SummaryHeader.IsOpen && IsLoaded)
            DispatcherQueue.TryEnqueue(() => { if (SummaryHeader.IsOpen && IsLoaded) SummaryGroup.StartBringIntoView(); });
    }

    void RefreshDraft()
    {
        loading = true;
        Copy(Interjection, draft.Text(Source.Host));
        Copy(ViewerName, draft.Name);
        Copy(Comment, draft.Text(Source.Viewer));
        loading = false;
        Buttons();

        void Copy(TextBox box, string value)
        {
            if (!composing.Contains(box) && box.Text != value) box.Text = value;
        }
    }

    void Edited(TextBox box)
    {
        if (loading || composing.Contains(box)) return;
        if (box == ViewerName) draft.Rename(box.Text);
        else draft.Type(box == Comment ? Source.Viewer : Source.Host, box.Text);
        Buttons();
    }

    void Buttons()
    {
        bool ready = show is { CanSave: true, Active: true };
        Interjection.IsEnabled = ViewerName.IsEnabled = Comment.IsEnabled = ready;
        CutIn.IsEnabled = ready && !composing.Contains(Interjection) && draft.CanSend(Source.Host);
        Add.IsEnabled = ready && !composing.Contains(ViewerName) && !composing.Contains(Comment) && draft.CanSend(Source.Viewer);
    }

    void SendKey(object sender, KeyRoutedEventArgs args)
    {
        if (args.Key != VirtualKey.Enter || Down(VirtualKey.Shift) || Down(VirtualKey.Menu) ||
            composing.Count != 0 || Down(VirtualKey.Control) != (ReferenceEquals(sender, Interjection))) return;
        args.Handled = true;
        if (!args.KeyStatus.WasKeyDown) _ = Send(ReferenceEquals(sender, Interjection) ? Source.Host : Source.Viewer);

        static bool Down(VirtualKey key) => Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key)
            .HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
    }

    void OnCutIn(object sender, RoutedEventArgs args) => _ = Send(Source.Host);
    void OnAdd(object sender, RoutedEventArgs args) => _ = Send(Source.Viewer);

    async Task Send(Source from)
    {
        if (!(from == Source.Host ? CutIn : Add).IsEnabled || show?.Run != draft.Run || draft.Begin(from) is not { } line) return;
        var ok = false;
        try
        {
            var run = line.Run;
            var text = line.Text;
            ok = from == Source.Host
                ? await station.Do("live.interject", new { run, text })
                : await station.Do("live.viewer", new { run, name = line.Name, text });
            if (ok && IsLoaded && show?.Run == run) goToEnd();
        }
        finally { draft.End(line, ok); }
    }
}
