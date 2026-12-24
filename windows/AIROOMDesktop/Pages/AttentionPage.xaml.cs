using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;

namespace AIROOM.Desktop.Pages;

/// <summary>What waits for the owner, sorted by urgency: members that cannot work, then
/// questions and decisions, then results to look at. Opening one never answers it.</summary>
public sealed partial class AttentionPage : HostPage
{
    sealed record Item(string Id, string Kind, string Title, string Detail, string Target, string TargetID);

    public AttentionPage() => InitializeComponent();

    protected override string ViewName => "attention";

    protected override void Opened()
    {
        Header.Title = T.Of("待你處理", "Needs Attention");
        Header.Description = T.Of("這裡只提醒，不會自動回答、重送或驗收。", "Reminders only. Nothing is answered, sent again or accepted for you.");
        Empty.Title = T.Of("沒有等你的事", "Nothing is waiting for you");
        Empty.Description = T.Of("有人問你問題、需要決定或結果可以驗收時，會出現在這裡。",
            "Questions, decisions and results to review will show up here.");
    }

    protected override void Show(Changes changes)
    {
        var ignored = View.Value<int>("ignored");
        ShowIgnoredButton.Visibility = When(ignored > 0);
        ShowIgnoredButton.Content = T.Of($"顯示已忽略的 {ignored} 件", $"Show {ignored} ignored");
        if (!changes.Any("items", "canIgnore")) return;
        var groups = GroupsOf(View.Entries<Item>("items"), View.Value<bool>("canIgnore"));
        Groups.ItemsSource = groups;
        Empty.Visibility = When(groups.Count == 0);
    }

    async void OnShowIgnored(object sender, RoutedEventArgs args) => await Station.Do("attention.showIgnored");

    List<AttentionGroup> GroupsOf(IReadOnlyList<Item> items, bool canIgnore)
    {
        (string Title, string[] Kinds)[] order =
        [
            (T.Of("先處理，成員才能繼續", "First, so members can go on"), ["login", "missing"]),
            (T.Of("等你回答或決定", "Waiting for your answer or decision"), ["question", "decision"]),
            (T.Of("等你看結果", "Ready for you to look at"), ["acceptance", "unknown"]),
        ];
        var groups = new List<AttentionGroup>();
        foreach (var (title, kinds) in order)
        {
            var rows = items.Where(item => kinds.Contains(item.Kind)).Select((item, index) =>
            {
                var (glyph, tone, label) = Look(item);
                return new AttentionRow(item.Title, item.Detail, glyph, tone, label, index == 0, index == 0 && groups.Count == 0, canIgnore, T.Of("忽略", "Ignore"),
                    () => MainWindow.Of(this)?.Open(SidebarTarget.Of(item.Target, item.TargetID)),
                    () => _ = Station.Do("attention.ignore", new { id = item.Id }));
            }).ToList();
            if (rows.Count > 0) groups.Add(new AttentionGroup(title, rows));
        }
        return groups;
    }

    static (string Glyph, StudioTone Tone, string Label) Look(Item item) => item.Kind switch
    {
        "login" => ("\uE8D7", StudioTone.Warning, T.Of("去登入", "Sign in")),
        "missing" => ("\uE783", StudioTone.Danger, T.Of("去設定", "Set up")),
        "question" => ("\uE9CE", StudioTone.Violet, T.Of("去回答", "Answer")),
        "decision" when item.Target == "memberCard" => ("\uEA80", StudioTone.Amber, T.Of("去看看", "Look")),
        "decision" => ("\uE8FD", StudioTone.Orange, T.Of("去處理", "Decide")),
        "acceptance" => ("\uE930", StudioTone.Moss, item.Target == "project" ? T.Of("去驗收", "Review") : T.Of("去確認", "Confirm")),
        _ => ("\uE7BA", StudioTone.Warning, T.Of("去核對", "Check")),
    };
}

/// <summary>One thing that waits for the owner, ready to draw.</summary>
public sealed record AttentionRow(string Title, string Detail, string Glyph, StudioTone Tone, string OpenLabel,
    bool IsFirstInGroup, bool IsFirstOnPage, bool CanIgnore, string IgnoreLabel, Action OpenAction, Action IgnoreAction)
{
    public Visibility DetailVisibility => Detail.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    public Visibility LineVisibility => IsFirstInGroup ? Visibility.Collapsed : Visibility.Visible;
    /// <summary>Only the most urgent row gets the filled button.</summary>
    public Style OpenStyle => (Style)Application.Current.Resources[IsFirstOnPage ? "StudioPrimaryButton" : "StudioButton"];
    public string OpenName => $"{OpenLabel}：{Title}";
    public string IgnoreName => $"{IgnoreLabel}：{Title}";

    public void Open() => OpenAction();
    public void Ignore() => IgnoreAction();
}

public sealed record AttentionGroup(string Title, IReadOnlyList<AttentionRow> Rows)
{
    public string Heading => $"{Title}　{Rows.Count}";
    public string HeadingName => T.Of($"{Title}，{Rows.Count} 件", $"{Title}, {Rows.Count}");
}
