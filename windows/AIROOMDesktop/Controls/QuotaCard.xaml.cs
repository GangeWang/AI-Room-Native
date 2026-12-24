using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>`QuotasPage.Window` in AIROOMHostKit. Times are seconds since 1970.</summary>
public sealed record QuotaSpan(string Id, string Label, double Remaining, double Used, double? ResetsAt);

/// <summary>`QuotasPage.Program` in AIROOMHostKit.</summary>
public sealed record QuotaProgram(string Id, IReadOnlyList<string> Members, string Source, string Today, string Recent,
    bool CanRefresh, bool IsRefreshing, string State, double? CheckedAt, IReadOnlyList<QuotaSpan> Windows);

/// <summary>One program's account. It is updated in place, so the keyboard stays where it is.</summary>
public sealed partial class QuotaCard : UserControl
{
    string program = "";

    public event Action<string>? RefreshRequested;

    public QuotaCard() => InitializeComponent();

    public void Set(QuotaProgram value)
    {
        program = value.Id;
        Mark.Set(value.Id, 36);
        NameText.Text = value.Id;
        MembersText.Text = T.Of("成員：", "Members: ") + string.Join(T.Of("、", ", "), value.Members);
        MembersText.Visibility = Shown(value.Members.Count > 0);
        SourceText.Text = value.Source;
        RefreshText.Text = T.Of("刷新額度", "Refresh Quota");
        AutomationProperties.SetName(RefreshButton, T.Of($"刷新 {value.Id} 的額度", $"Refresh {value.Id} quota"));
        RefreshButton.IsEnabled = value.CanRefresh;
        Ring.IsActive = value.IsRefreshing;
        Ring.Visibility = Shown(value.IsRefreshing);
        AutomationProperties.SetName(Ring, T.Of("查詢中", "Checking"));
        TodayText.Text = T.Of("今天：", "Today: ") + value.Today;
        RecentText.Text = T.Of("近 60 天：", "Last 60 days: ") + value.Recent;

        var note = value.State switch
        {
            "stale" => ("\uE823", T.Of("上次資料已過期，請重新整理；過期不代表額度耗盡。", "Previous sample is stale; refresh it. Stale data does not mean exhausted quota.")),
            "noData" => ("\uE9CE", T.Of("官方執行端目前未提供可驗證的額度資料；請確認登入狀態。", "Official executable did not return verifiable quota data. Check sign-in.")),
            "never" => ("", T.Of("尚未查詢，按「刷新額度」讀取官方帳號回報。", "Not checked yet. Select Refresh Quota to query the official executable.")),
            _ => ("", ""),
        };
        Note.Visibility = Shown(note.Item2.Length > 0);
        NoteIcon.Glyph = note.Item1;
        NoteIcon.Visibility = Shown(note.Item1.Length > 0);
        NoteText.Text = note.Item2;

        Windows.Children.Clear();
        foreach (var span in value.Windows) Windows.Children.Add(Block(value.Id, span));
        Windows.Visibility = Shown(value.Windows.Count > 0);
        CheckedText.Text = value.CheckedAt is { } at ? T.Of("檢查時間：", "Checked: ") + Local(at).ToString("G") : "";
        CheckedText.Visibility = Shown(value.CheckedAt is not null);
    }

    StackPanel Block(string program, QuotaSpan span)
    {
        var left = T.Of($"{span.Remaining:0.0}% 剩餘", $"{span.Remaining:0.0}% remaining");
        var meter = new StudioMeter();
        meter.Set(span.Remaining, $"{program} {span.Label} {left}");
        var block = new StackPanel { Spacing = 6 };
        var divider = (DataTemplate)Resources["Divider"];
        block.Children.Add(Line(Text(span.Label, "StudioBodyStrong"), Text(left, "StudioBody")));
        block.Children.Add(meter);
        block.Children.Add(Line(Text(T.Of($"{span.Used:0.0}% 已使用", $"{span.Used:0.0}% used"), "StudioCaption"),
            Text(span.ResetsAt is { } at ? T.Of("重置：", "Resets: ") + Local(at).ToString("g") : T.Of("未提供重置時間", "No reset time provided"), "StudioCaption")));
        block.Children.Add((UIElement)divider.LoadContent());
        return block;
    }

    static Grid Line(TextBlock start, TextBlock end)
    {
        var grid = new Grid { ColumnSpacing = 12 };
        grid.ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        Grid.SetColumn(end, 1);
        grid.Children.Add(start);
        grid.Children.Add(end);
        return grid;
    }

    static TextBlock Text(string words, string style) => new() { Text = words, Style = (Style)Application.Current.Resources[style] };
    static DateTime Local(double seconds) => DateTimeOffset.FromUnixTimeMilliseconds((long)(seconds * 1000)).LocalDateTime;
    static Visibility Shown(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;

    void OnRefresh(object sender, RoutedEventArgs args) => RefreshRequested?.Invoke(program);
}
