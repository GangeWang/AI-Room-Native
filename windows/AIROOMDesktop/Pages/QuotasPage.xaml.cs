using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;

namespace AIROOM.Desktop.Pages;

/// <summary>What each program's account has left, as its official program reports it.</summary>
public sealed partial class QuotasPage : HostPage
{
    readonly Dictionary<string, (QuotaProgram Value, QuotaCard Card)> cards = [];
    /// <summary>A sample grows old without anything changing, so the host is asked to look again.</summary>
    readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(30) };

    public QuotasPage()
    {
        InitializeComponent();
        timer.Tick += async (_, _) => { if (View.IsCurrent) await Station.Do("quotas.recheck"); };
    }

    protected override string ViewName => "quotas";

    protected override void Opened()
    {
        Header.Title = T.Of("用量與額度", "Usage & Quotas");
        Header.Description = T.Of("直接查詢官方執行端回報的訂閱限制。不是 Token 推算，也不是 ChatGPT／Claude App 的帳單。",
            "Subscription limits from official executable reports, not estimates derived from tokens or billing.");
        RefreshAllButton.Content = T.Of("全部刷新", "Refresh All");
        Privacy.Text = T.Of("資料只暫存於本次執行期間，超過 15 分鐘標示過期。這項查詢不會傳送聊天室內容，也不讀取 Token；Claude 只有在確認 /usage 為內建命令後才會呼叫。",
            "Samples are kept in memory and expire after 15 minutes. No chat transcript or token is read; Claude runs /usage only after verifying it is a built-in command.");
        timer.Start();
    }

    protected override void Left() => timer.Stop();

    protected override void Show(Changes changes)
    {
        RefreshAllButton.IsEnabled = View.Value<bool>("canRefreshAll");
        if (!changes.Any("programs")) return;
        var programs = View.Entries<QuotaProgram>("programs");
        for (var index = 0; index < programs.Count; index++)
        {
            var value = programs[index];
            if (!cards.TryGetValue(value.Id, out var shown))
            {
                var card = new QuotaCard();
                card.RefreshRequested += program => _ = Station.Do("quotas.refresh", new { program });
                Programs.Children.Insert(index, card);
                shown = (null!, card);
            }
            if (!ReferenceEquals(shown.Value, value)) shown.Card.Set(value);
            cards[value.Id] = (value, shown.Card);
        }
    }

    async void OnRefreshAll(object sender, RoutedEventArgs args) => await Station.Do("quotas.refreshAll");
}
