using System.Text.Json;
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

    // The same file can be offered again. Keep the exact identity displayed
    // to the owner, including when the host changes before the reply arrives.
    internal sealed record Decision(string Copy, string ID)
    {
        public static Decision? Read(HostView view, string path)
        {
            if (!view.IsCurrent || view.IsGone || view.Value<string>(path) is not { Length: > 0 } copy) return null;
            var value = view.Value<JsonElement>("questionID");
            if (value.ValueKind != JsonValueKind.String || value.GetString() is not { Length: 36 } id ||
                !Guid.TryParseExact(id, "D", out var parsed) || parsed == Guid.Empty) return null;
            return new(copy, id);
        }
    }

    public static string Title => T.Of("目前存檔無法驗證", "Current data could not be verified");
    public static string Text => T.Of("繼續後會覆蓋目前存檔。原始副本已保留在下方位置，但可能無法還原。",
        "Continuing replaces your current data. The original copy is at the location below and may not be restorable.");
    public static string Replace => T.Of("繼續覆蓋目前資料", "Replace current data");

    readonly MainWindow window;
    readonly FrameworkElement content;
    readonly Workstation station;
    readonly HostView view;
    Decision? asked;
    ContentDialog? pending;

    public RestoreQuestion(MainWindow window, FrameworkElement content, Workstation station)
    {
        (this.window, this.content, this.station) = (window, content, station);
        view = station.Host.Open("restoreQuestion");
        view.Changed += _ => Ask();
        content.Loaded += (_, _) => Ask();
        content.Unloaded += (_, _) => Invalidate();
        Ask();
    }

    void Invalidate()
    {
        // A host restart can reuse the same path for a different question.
        var previous = pending;
        pending = null;
        asked = null;
        if (previous is { IsLoaded: true }) previous.Hide();
    }

    async void Ask()
    {
        var question = Decision.Read(view, "copy");
        if (question == asked) return;
        Invalidate();
        if (question is null || !content.IsLoaded || content.XamlRoot is not { } root) return;
        var path = new TextBlock { Text = question.Copy.Replace('/', '\\'), Style = Words("StudioSubtitle"), IsTextSelectionEnabled = true };
        var dialog = new ContentDialog
        {
            Title = Title,
            Content = new ScrollViewer
            {
                Content = new StackPanel { Spacing = 12, MaxWidth = 470, Children = { new TextBlock { Text = Text, Style = Words("StudioBody") }, path } },
            },
            PrimaryButtonText = Replace, PrimaryButtonStyle = (Style)Application.Current.Resources["StudioDangerButton"],
            // Hide, Escape and an interrupted close all return None. Only an
            // explicit button choice may discard the pending restore.
            SecondaryButtonText = T.Of("取消", "Cancel"), DefaultButton = ContentDialogButton.Secondary,
        };
        asked = question;
        pending = dialog;
        bool Current() => ReferenceEquals(pending, dialog) && content.IsLoaded && ReferenceEquals(content.XamlRoot, root);
        dialog.Opened += (_, _) => { if (!Current()) dialog.Hide(); };
        var result = await Dialogs.Show(dialog, root, Current);
        if (!Current()) return;
        pending = null;
        if (result is ContentDialogResult.Primary or ContentDialogResult.Secondary)
            await Answer(station, window, question, replace: result == ContentDialogResult.Primary);
    }

    public static async Task Answer(Workstation station, MainWindow? window, Decision question, bool replace)
    {
        if (question != Decision.Read(station.Host.Open("restoreQuestion"), "copy")) return;
        var done = await station.Ask<Done>(replace ? "restoreQuestion.confirm" : "restoreQuestion.cancel",
            new { questionID = question.ID });
        if (done?.Words is { Length: > 0 } words) window?.Tell(words);
    }

    static Style Words(string style) => (Style)Application.Current.Resources[style];
}
