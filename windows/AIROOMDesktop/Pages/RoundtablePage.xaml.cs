using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages;

/// <summary>圓桌: the topics on the left; on the right the chosen topic's stage, the form for a new one,
/// or the versions side by side. The key is a topic, "new", or a topic followed by "#compare".</summary>
public sealed partial class RoundtablePage : HostPage
{
    RoundtableDetail? topic;
    bool isComposing, isComparing;

    public RoundtablePage()
    {
        InitializeComponent();
        Topics.Chosen += Choose;
        Topics.DeleteAsked += Delete;
        Topic.CompareAsked += () => Compares(true);
        Compare.Closed += () => Compares(false);
        Compare.Adopted += async agent => await Station.Do("roundtable.adopt", new { topic = topic!.Id, agent });
        Form.Closed += () => Composes(false);
        LegacyHead.Toggled += () => LegacyRows.Visibility = When(LegacyHead.IsOpen);
    }

    protected override string ViewName => "roundtable";

    protected override void Opened()
    {
        Heading.Text = T.Of("圓桌", "Roundtable");
        NewButton.Content = T.Of("開新議題", "New topic");
        Empty.Title = T.Of("還沒有議題", "No topics yet");
        Empty.Description = T.Of("開一個新議題：評審、比稿或方案比較。", "Open a topic: review, candidates or proposals.");
        LegacyHead.Text = T.Of("舊版圓桌紀錄", "Older roundtables");
        LegacyRows.Visibility = Visibility.Collapsed;
        Topic.Start(Station);
        Form.Start(Station);
        isComposing = Target.Key == "new";
        isComparing = Target.Key.EndsWith("#compare");
        if (Guid.TryParse(Target.Key.Split('#')[0], out var named)) _ = Station.Do("roundtable.show", new { topic = named });
    }

    protected override void Show(Changes changes)
    {
        var before = topic?.Id;
        topic = View.Value<RoundtableDetail>("topic");
        var topics = View.Entries<RoundtableRow>("topics");
        var form = View.Value<RoundtableFormData>("form")!;
        Topics.Show(topics, isComposing ? null : topic?.Id);
        NewButton.IsEnabled = form.CanOpen;
        if (changes.Any("legacy")) DrawLegacy(View.Entries<RoundtableOldTopic>("legacy"));
        if (isComposing) Form.Show(form, View.Entries<MemberLook>("members"));
        if (topic is { } detail)
        {
            var versions = View.Entries<RoundtableVersion>("versions");
            Topic.Show(detail, versions, View.Entries<RoundtableVersion>("reviews"), View.Entries<RoundtableSaid>("entries"),
                View.Entries<RoundtableProject>("projects"), View.Value<bool>("isRunning"));
            if (isComparing) Compare.Show(versions, Station.Art);
            if (before is not null && before != detail.Id) Scroll.ChangeView(null, 0, null, disableAnimation: true);
        }
        Arrange();
    }

    void Arrange()
    {
        var comparing = isComparing && !isComposing && topic is not null;
        Compare.Visibility = When(comparing);
        Scroll.Visibility = When(!comparing && (isComposing || topic is not null));
        Form.Visibility = When(isComposing);
        Topic.Visibility = When(!isComposing && topic is not null);
        Empty.Visibility = When(!isComposing && topic is null);
    }

    void Composes(bool isOn)
    {
        isComposing = isOn;
        isComparing = false;
        Show(new Changes(null));
        Scroll.ChangeView(null, 0, null, disableAnimation: true);
        if (isOn) Form.Focus();
        else NewButton.Focus(FocusState.Programmatic);
    }

    void Compares(bool isOn)
    {
        isComparing = isOn;
        Show(new Changes(null));
        if (isOn) Compare.Focus();
    }

    void OnNew(object sender, RoutedEventArgs args) => Composes(true);

    async void Choose(Guid id)
    {
        isComposing = isComparing = false;
        if (await Station.Do("roundtable.show", new { topic = id }) && View.IsCurrent) Show(new Changes(null));
    }

    async void Delete(RoundtableRow row)
    {
        if (await Dialogs.Confirm(XamlRoot, T.Of("刪除這個議題和它的審議紀錄？", "Delete this topic and its deliberation?"), row.Title,
                T.Of("刪除議題", "Delete topic")))
            await Station.Do("roundtable.delete", new { topic = row.Id });
    }

    void DrawLegacy(IReadOnlyList<RoundtableOldTopic> old)
    {
        Legacy.Visibility = When(old.Count > 0);
        LegacyRows.Children.Clear();
        var caption = (Style)Application.Current.Resources["StudioCaption"];
        foreach (var one in old)
        {
            var rows = new StackPanel { Spacing = 4 };
            rows.Children.Add(new TextBlock { Text = one.Question, Style = (Style)Application.Current.Resources["StudioBodyStrong"], MaxLines = 2, TextTrimming = TextTrimming.CharacterEllipsis, IsTextSelectionEnabled = true });
            foreach (var result in one.Results)
                rows.Children.Add(new TextBlock { Text = result.Name + T.Of("：", ": ") + result.Text, Style = caption, TextWrapping = TextWrapping.Wrap, MaxLines = 3, IsTextSelectionEnabled = true });
            LegacyRows.Children.Add(rows);
        }
    }
}
