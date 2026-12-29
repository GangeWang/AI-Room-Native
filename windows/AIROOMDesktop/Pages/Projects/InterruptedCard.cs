using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>A deletion that was cut off. With its copies in place the project comes back whole; without
/// them the owner puts the folder back or gives the record up.</summary>
internal sealed partial class InterruptedCard : UserControl
{
    readonly Workstation station;
    readonly TextBlock title = Text("StudioBodyStrong"), note = Text("StudioCaption"), id = Text("StudioCaption");
    readonly Button show = Button(), recover = Button(), again = Button(), dismiss = Button();
    InterruptedDeletion? item;

    public InterruptedCard(Workstation station)
    {
        this.station = station;
        IsTabStop = false;
        (id.FontFamily, id.IsTextSelectionEnabled) = (new FontFamily("Consolas"), true);
        Content = new Border
        {
            Style = (Style)Application.Current.Resources["StudioWell"],
            Child = new StackPanel
            {
                Spacing = 6,
                Children = { new StudioBadge { Text = T.Of("專案刪除中斷", "Interrupted deletion"), Glyph = "\uE7BA", Tone = StudioTone.Warning, HorizontalAlignment = HorizontalAlignment.Left }, title, note, id, show, recover, again, dismiss },
            },
        };
        show.Content = T.Of("在檔案總管顯示副本", "Show copies in File Explorer");
        recover.Content = T.Of("復原專案與會議室", "Recover project and room");
        again.Content = T.Of("重新檢查", "Check again");
        dismiss.Content = T.Of("不復原，移除這筆紀錄…", "Discard recovery record…");
        // A small one like the others.
        (dismiss.Style, dismiss.FontSize, dismiss.MinHeight, dismiss.Padding) = ((Style)Application.Current.Resources["StudioDangerButton"], 12, 24, new Thickness(9, 2, 9, 3));
        show.Click += async (_, _) =>
        {
            if (item is not { Copies: { } copies } known || await SystemFiles.RevealAsync(copies)) return;
            if (!IsLoaded || item != known) return;
            station.Refuse(SystemFiles.RevealProblem(copies));
            await station.Do("projects.lookForInterrupted");
        };
        recover.Click += async (_, _) => { if (item is { } known && await station.Do("projects.recover", new { project = known.Id })) this.OpenProject(known.Id); };
        again.Click += (_, _) => _ = station.Do("projects.lookForInterrupted");
        dismiss.Click += (_, _) => Dismiss();
    }

    public void Show(InterruptedDeletion next, bool canDelete)
    {
        item = next;
        title.Text = next.Title;
        AutomationProperties.SetName(this, T.Of($"專案刪除中斷：{next.Title}", $"Interrupted deletion: {next.Title}"));
        note.Text = next.CanDismiss
            ? T.Of("找不到原副本。請到「設定與連接」的「資料與備份」，從 AI Room 回收區還原專案副本，再回來重新檢查。", "Original copies not found. In Settings & Connections → Data & Backup, restore the project copies from AI Room Trash, then check again.")
            : T.Of("無法確認原副本。請檢查資料夾和讀取權限，再重新檢查。", "Could not verify the original copies. Check the folder and read permissions, then try again.");
        id.Text = next.Id.ToString().ToUpperInvariant();
        var hasCopies = next.Copies is not null;
        show.Visibility = recover.Visibility = hasCopies ? Visibility.Visible : Visibility.Collapsed;
        note.Visibility = id.Visibility = again.Visibility = hasCopies ? Visibility.Collapsed : Visibility.Visible;
        dismiss.Visibility = !hasCopies && next.CanDismiss ? Visibility.Visible : Visibility.Collapsed;
        recover.IsEnabled = dismiss.IsEnabled = canDelete;
    }

    async void Dismiss()
    {
        if (item is not { } known) return;
        var text = T.Of($"移除後就無法再用這筆紀錄復原「{known.Title}」及其會議室。所有資料夾和 AI Room 回收區內容都會保留。",
            $"You will no longer be able to recover “{known.Title}” and its room from this record. All folders and items in AI Room Trash will be kept.");
        if (await Dialogs.Confirm(XamlRoot, T.Of("移除這筆復原紀錄？", "Discard this recovery record?"), $"{text}\n\n{known.Id.ToString().ToUpperInvariant()}", T.Of("移除紀錄", "Discard record")))
            await station.Do("projects.dismiss", new { project = known.Id });
    }

    static TextBlock Text(string style) => new() { Style = (Style)Application.Current.Resources[style] };
    static Button Button() => new() { Style = (Style)Application.Current.Resources["StudioSmallButton"], HorizontalAlignment = HorizontalAlignment.Left };
}
