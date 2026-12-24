using AIROOM.Client;
using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Shell;

/// <summary>
/// Before a restore replaces data that could not be verified, the owner has to say so, and nothing
/// is saved until then. The window asks once, wherever the owner is. When the answer could not be
/// carried out the question stays, and the settings page shows it.
/// </summary>
internal sealed class RestoreQuestion
{
    sealed record Done(string? Words);

    public static string Title => T.Of("目前存檔無法驗證", "Current data could not be verified");
    public static string Text => T.Of("繼續後會覆蓋目前存檔。原始副本已保留在下方位置，但可能無法還原。",
        "Continuing replaces your current data. The original copy is at the location below and may not be restorable.");
    public static string Replace => T.Of("繼續覆蓋目前資料", "Replace current data");

    readonly MainWindow window;
    readonly FrameworkElement content;
    readonly Workstation station;
    readonly HostView view;
    string? asked;

    public RestoreQuestion(MainWindow window, FrameworkElement content, Workstation station)
    {
        (this.window, this.content, this.station) = (window, content, station);
        view = station.Host.Open("restoreQuestion");
        view.Changed += _ => Ask();
    }

    async void Ask()
    {
        var copy = view.IsCurrent ? view.Value<string>("copy") : null;
        if (copy == asked) return;
        asked = copy;
        if (copy is null || content.XamlRoot is not { } root) return;
        var path = new TextBlock { Text = copy.Replace('/', '\\'), Style = Words("StudioSubtitle"), IsTextSelectionEnabled = true };
        var dialog = new ContentDialog
        {
            Title = Title,
            Content = new ScrollViewer
            {
                Content = new StackPanel { Spacing = 12, MaxWidth = 470, Children = { new TextBlock { Text = Text, Style = Words("StudioBody") }, path } },
            },
            PrimaryButtonText = Replace, PrimaryButtonStyle = (Style)Application.Current.Resources["StudioDangerButton"],
            CloseButtonText = T.Of("取消", "Cancel"), DefaultButton = ContentDialogButton.Close,
        };
        var replace = await Dialogs.Show(dialog, root) == ContentDialogResult.Primary;
        // The core may have been restarted meanwhile, and then nothing is being asked any more.
        if (asked == copy) await Answer(station, window, replace);
    }

    public static async Task Answer(Workstation station, MainWindow? window, bool replace)
    {
        var done = await station.Ask<Done>(replace ? "restoreQuestion.confirm" : "restoreQuestion.cancel");
        if (done?.Words is { Length: > 0 } words) window?.Tell(words);
    }

    static Style Words(string style) => (Style)Application.Current.Resources[style];
}
