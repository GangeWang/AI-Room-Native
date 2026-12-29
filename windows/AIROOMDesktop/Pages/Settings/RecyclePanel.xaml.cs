using System.Text.Json;
using AIROOM.Client;
using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Item = AIROOM.Desktop.Pages.Settings.RecycledCopies.Item;

namespace AIROOM.Desktop.Pages.Settings;

/// <summary>Read when the storage tab opens or the owner refreshes. Never auto-select a copy.</summary>
public sealed partial class RecyclePanel : UserControl
{
    readonly RecycledCopies copies = new();
    Workstation station = null!;
    HostView? settings;
    IReadOnlyList<Item>? displayed;
    bool active, readFailed, warned;

    public RecyclePanel()
    {
        InitializeComponent();
        Loaded += (_, _) => { if (settings is { } view) Show(view); };
        Unloaded += (_, _) => copies.Access(false, false);
    }

    public void Open(Workstation station)
    {
        this.station = station;
        Header.Title = T.Of("AI Room 回收區", "AI Room Trash");
        RefreshText.Text = T.Of("重新讀取", "Refresh");
        AutomationProperties.SetName(RefreshButton, T.Of("重新讀取 AI Room 回收區", "Refresh AI Room Trash"));
        DescriptionText.Text = T.Of("這裡保留工位副本、快照、專案副本和指揮室交回後的工作樹與 Git 資料。還原時保留原名和原位置，不會覆蓋現有項目。",
            "AI Room keeps task copies, snapshots, project copies, and worktrees and Git data after handback. Restore returns an item to its original name and location without overwriting anything.");
        CapacityWarning.Text = T.Of("回收區和原地保留項目共占用至少 1 GiB。AI Room 不會自動刪除，請逐筆確認哪些項目不再需要。",
            "Trash and items kept in place use at least 1 GiB. Nothing is deleted automatically. Review each item before deleting it.");
        Copies.PlaceholderText = T.Of("選擇一筆項目", "Select an item");
        AutomationProperties.SetName(Copies, T.Of("回收區項目", "Items in AI Room Trash"));
        OriginalTitle.Text = T.Of("原位置", "Original location");
        StoredTitle.Text = T.Of("回收區位置", "Location in AI Room Trash");
        ProjectHint.Text = T.Of("還原整份專案副本後，若專案頁還沒有這個專案，請從該頁的復原清單復原專案和會議室。",
            "After restoring all copies of a project, check the Projects page. If the project is missing, use the recovery list there to recover it and its room.");
        CannotRestore.Text = T.Of("這筆項目無法還原。請先檢查留下的內容，再決定是否永久刪除。",
            "This item cannot be restored. Check what remains before deciding whether to delete it permanently.");
        RestoreButton.Content = T.Of("還原到原位置…", "Restore to original location…");
        RetryButton.Content = T.Of("重試移入回收區…", "Retry moving to Trash…");
        DeleteButton.Content = T.Of("永久刪除…", "Delete permanently…");
    }

    public void SetActive(bool visible)
    {
        active = visible;
        if (!visible) warned = false;
        if (settings is { } view) Show(view);
    }

    public void Show(HostView view)
    {
        settings = view;
        bool entering = !copies.Available;
        copies.Access(Current() && view.Value<bool>("canRestore"), view.Value<string>("question") is not null);
        if (!copies.Available) readFailed = false;
        Render();
        if (entering && copies.Available) _ = Refresh();
    }

    bool Current() => active && IsLoaded && IsEnabled && station.IsOpen && settings is { IsCurrent: true, IsGone: false };

    void Render()
    {
        var rows = copies.Items;
        if (!ReferenceEquals(displayed, rows))
        {
            displayed = rows;
            Copies.ItemsSource = rows?.Select((row, i) =>
                $"{i + 1} · {When(row)} · {row.Size} · {Path.GetFileName(row.Path.TrimEnd('\\', '/'))}").ToArray();
            Copies.SelectedIndex = -1;
        }
        RefreshButton.IsEnabled = Copies.IsEnabled = copies.Available && !copies.Busy;
        Copies.Visibility = rows is { Count: > 0 } ? Visibility.Visible : Visibility.Collapsed;
        StatusText.Text = (copies.Available, copies.Busy, readFailed, rows?.Count) switch
        {
            (false, _, _, _) => T.Of("請等目前的工作結束並處理待確認的恢復要求。", "Wait for work to finish and answer any pending restore question."),
            (_, true, _, _) => T.Of("處理中…", "Working…"),
            (_, _, true, _) => T.Of("無法取得完整清單，請重新讀取。", "Could not load the full list. Refresh to try again."),
            (_, _, _, null) => T.Of("按「重新讀取」查看回收區。", "Select Refresh to view items."),
            (_, _, _, 0) => T.Of("回收區是空的。", "AI Room Trash is empty."),
            (_, _, _, 1) => T.Of("共 1 筆", "1 item") + " · " + copies.Usage,
            (_, _, _, var n) => T.Of($"共 {n} 筆", $"{n} items") + " · " + copies.Usage
        };
        if (copies.RetainedCount is > 0)
            StatusText.Text += T.Of($" · 其中 {copies.RetainedCount} 筆原地保留", $" · {copies.RetainedCount} kept in place");
        if (copies.UnavailableCount is > 0)
            StatusText.Text += T.Of($" · {copies.UnavailableCount} 筆無法核對", $" · {copies.UnavailableCount} unverified");
        CapacityWarning.Visibility = copies.Warn ? Visibility.Visible : Visibility.Collapsed;
        ShowSelection();
    }

    void OnSelected(object sender, SelectionChangedEventArgs args)
    {
        copies.Select(Copies.SelectedIndex);
        ShowSelection();
    }

    static string When(Item item) => item.IsUnavailable ? T.Of("無法核對", "Unverified")
        : item.IsRetained ? T.Of("原地保留", "Kept in place") : SettingsWords.Moment(item.RecycledAt!.Value);

    void ShowSelection()
    {
        bool retained = copies.Selected is { IsRetained: true };
        bool unavailable = copies.Selected is { IsUnavailable: true };
        RecycledText.Text = copies.Selected is { } item ? (retained || unavailable ? "" : T.Of("回收時間 ", "Moved on ")) + When(item) + " · " + item.Size : "";
        OriginalTitle.Visibility = OriginalText.Visibility = unavailable ? Visibility.Collapsed : Visibility.Visible;
        OriginalText.Text = copies.Selected?.Path ?? "";
        StoredText.Text = copies.Selected?.Location ?? "";
        Details.Visibility = copies.Selected is null ? Visibility.Collapsed : Visibility.Visible;
        StoredTitle.Visibility = StoredText.Visibility = retained ? Visibility.Collapsed : Visibility.Visible;
        var manual = copies.Selected?.ManualNotice;
        RetainedNotice.Text = copies.Selected?.UnavailableNotice ?? copies.Selected?.RetainedNotice ?? manual ?? "";
        RetainedNotice.Visibility = retained || unavailable || manual is not null ? Visibility.Visible : Visibility.Collapsed;
        RetryButton.Visibility = retained ? Visibility.Visible : Visibility.Collapsed;
        CannotRestore.Visibility = copies.Selected is { CanRestore: false, IsRetained: false, IsUnavailable: false, ManualNotice: null } ? Visibility.Visible : Visibility.Collapsed;
        ProjectHint.Visibility = copies.Selected is { CanRestore: true } ? Visibility.Visible : Visibility.Collapsed;
        RetryButton.IsEnabled = retained && copies.Available && !copies.Busy;
        DeleteButton.Visibility = retained || unavailable ? Visibility.Collapsed : Visibility.Visible;
        RestoreButton.Visibility = manual is null ? DeleteButton.Visibility : Visibility.Collapsed;
        DeleteButton.IsEnabled = !retained && !unavailable && copies.Selected is not null && copies.Available && !copies.Busy;
        RestoreButton.IsEnabled = DeleteButton.IsEnabled && copies.Selected is { CanRestore: true };
    }

    async void OnRefresh(object sender, RoutedEventArgs args) => await Refresh();

    async Task Refresh()
    {
        if (!Current() || !copies.Available || copies.Busy) return;
        var read = copies.Refresh(() => station.Ask<Item[]>("settings.recycleList"));
        Render();
        try { await read; }
        catch (JsonException) { /* The list stays empty and no action is available. */ }
        readFailed = copies.Available && copies.Items is null;
        Render();
        // Storage can open with the recycle panel below the fold. Announce a large list once.
        if (Current() && copies.Items is not null)
        {
            if (copies.Warn && !warned) station.Tell(CapacityWarning.Text);
            warned = copies.Warn;
        }
    }

    async void OnRestore(object sender, RoutedEventArgs args) => await Apply(delete: false);
    async void OnDelete(object sender, RoutedEventArgs args) => await Apply(delete: true);
    async void OnRetry(object sender, RoutedEventArgs args) => await Apply(delete: false, retry: true);

    async Task Apply(bool delete, bool retry = false)
    {
        bool refresh = false;
        var operation = copies.Decide(delete, Current, row => Confirm(row, delete), async (call, request) =>
        {
            await station.Host.Call(call, request);
            return true;
        }, async item =>
        {
            refresh = await Dialogs.Confirm(XamlRoot, T.Of("原位置已有同名項目", "Name already in use"),
                T.Of("未還原，也未覆蓋任何項目。請先移開下列位置的同名項目，再重新讀取並選取要還原的項目。現在要重新讀取嗎？",
                    "Nothing was restored or overwritten. Move the existing item aside, then refresh and select the item to restore again. Refresh now?")
                + "\n\n" + item.Path, T.Of("重新讀取", "Refresh"), isDestructive: false);
        }, retry);
        Render();
        try
        {
            if (await operation == true)
            {
                station.Tell(retry ? T.Of("已將快照移入回收區。", "The snapshot was moved to Trash.")
                    : delete ? T.Of("已永久刪除這筆項目。", "The item was permanently deleted.")
                    : T.Of("已還原到原位置。", "The item was restored to its original location."));
                refresh = true;
            }
        }
        catch (HostException error) { station.Refuse(Workstation.Words(error)); refresh = retry || error.Code == "recycleRecordPending"; }
        finally { Render(); }
        if (refresh) await Refresh();
    }

    Task<bool> Confirm(Item item, bool delete)
    {
        if (item.IsRetained)
            return Dialogs.Confirm(XamlRoot, T.Of("將這份停用的快照移入回收區？", "Move this inactive snapshot to Trash?"),
                T.Of("移入後仍可還原到原位置。", "You can restore it to its original location.")
                + $"\n\n{item.Size}\n{item.Path}", T.Of("移入回收區", "Move to Trash"), isDestructive: false);
        var title = delete ? T.Of("永久刪除這筆項目？", "Permanently delete this item?")
            : T.Of("還原這筆項目？", "Restore this item?");
        var note = delete ? T.Of("只刪除下列回收區項目及其內容。刪除後無法還原。", "Only this item and its contents in AI Room Trash will be deleted. This cannot be undone.")
            : T.Of("還原到原位置。若原位置已有同名項目，會停止還原。", "Restore to the original location. An existing item with the same name will stop the restore.");
        var label = delete ? T.Of("永久刪除", "Delete permanently") : T.Of("還原", "Restore");
        return Dialogs.Confirm(XamlRoot, title,
            $"{note}\n\n{SettingsWords.Moment(item.RecycledAt!.Value)} · {item.Size}\n{OriginalTitle.Text}\n{item.Path}\n\n{StoredTitle.Text}\n{item.Location}",
            label, isDestructive: delete);
    }
}
