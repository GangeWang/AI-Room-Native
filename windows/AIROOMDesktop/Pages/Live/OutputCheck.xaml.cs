using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Live;

/// <summary>Both tabs offer the same way to resolve a stop. Saving and starting may be blocked.</summary>
public sealed partial class OutputCheck : UserControl
{
    LiveState? current;
    Workstation station = null!;
    bool asking;

    public OutputCheck()
    {
        InitializeComponent();
        Retry.Content = T.Of("重試停止", "Retry stop");
        Confirm.Content = T.Of("已在 OBS 確認停止", "I checked OBS");
    }

    internal void Update(Workstation station, LiveState state)
    {
        this.station = station;
        current = state;
        var obs = state.Obs;
        Visibility = obs.Pending && !state.Show.Active ? Visibility.Visible : Visibility.Collapsed;
        if (Visibility != Visibility.Visible) return;
        Status.Text = obs.CanConfirm
            ? T.Of("請先到 OBS 確認上一場的輸出狀態。", "Check the previous show's outputs in OBS.")
            : T.Of("正在等待 OBS 停止輸出…", "Waiting for OBS to stop its outputs…");
        Detail.Text = obs.Warning ?? obs.Status ?? "";
        Detail.Visibility = Detail.Text.Length == 0 ? Visibility.Collapsed : Visibility.Visible;
        Actions.Visibility = obs.CanConfirm ? Visibility.Visible : Visibility.Collapsed;
        Retry.Visibility = obs.CanRetry ? Visibility.Visible : Visibility.Collapsed;
        Retry.IsEnabled = obs.CanRetry && !asking;
        Confirm.IsEnabled = obs.CanConfirm && !asking;
    }

    void OnRetry(object sender, RoutedEventArgs args) => _ = Resolve(false);
    void OnConfirm(object sender, RoutedEventArgs args) => _ = Resolve(true);

    async Task Resolve(bool manual)
    {
        if (asking || current is not { Show.Active: false, Obs.CanConfirm: true } state || (!manual && !state.Obs.CanRetry)) return;
        asking = true;
        Update(station, state);
        try
        {
            var run = state.Show.Run;
            if (manual && !await Dialogs.Confirm(XamlRoot, T.Of("已確認 OBS 停止輸出？", "Have OBS outputs stopped?"),
                T.Of("請先在 OBS 檢查這一場的錄影與串流。按下確認只會解除等待，不會替你停止 OBS。",
                     "Check recording and streaming for this show in OBS. Confirming clears the warning without stopping OBS."),
                T.Of("已確認停止", "Confirm stopped"), isDestructive: false)) return;
            if (!IsLoaded || current?.Show.Run != run || current.Obs.CanConfirm != true) return;
            if (manual) await station.Do("live.confirmStop", new { run, confirmed = true });
            else await station.Do("live.retryStop", new { run });
        }
        finally
        {
            asking = false;
            if (current is not null) Update(station, current);
        }
    }
}
