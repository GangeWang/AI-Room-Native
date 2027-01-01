using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Settings;

/// <summary>The backups on this computer: look inside one before restoring it.</summary>
public sealed partial class BackupsPanel : UserControl
{
    Workstation station = null!;
    KeyedChildren<BackupRow> rows = null!;
    PreviewLook? preview;

    public BackupsPanel() => InitializeComponent();

    public void Open(Workstation station)
    {
        this.station = station;
        rows = new KeyedChildren<BackupRow>(Rows, _ => new BackupRow(station));
        Header.Title = T.Of("加密備份與恢復", "Encrypted Backups & Restore");
        RefreshText.Text = T.Of("重新整理", "Refresh");
        BackUpButton.Content = T.Of("立即備份", "Create Backup");
        OtherFileButton.Content = T.Of("從其他檔案恢復…", "Restore from a file…");
        About.Text = T.Of("備份包含話題、茶歇室、圓桌、專案、人物卡與記憶，加密的金鑰由這個 Windows 帳號保管，所以只能在這台電腦打開。附件與圖片留在原處，不在備份檔裡；官方 CLI 的登入憑證不包含在內。",
            "Backups hold topics, lounge, roundtables, projects, member cards and memories. This Windows account keeps the key, so they only open on this computer. Attachments and pictures stay where they are and aren't in the file; CLI sign-ins are never included.");
        RestoreButton.Content = T.Of("恢復這份備份…", "Restore this backup…");
        BusyText.Text = T.Of("有成員正在工作時不能恢復；等工作結束或全部中止後再試。", "Can't restore while members are working; wait or stop everything first.");
        UnreadableText.Text = T.Of("可能已損壞、被改過，或是用另一台電腦的金鑰加密的。目前的資料沒有任何改變。", "It may be damaged, altered, or sealed with another computer's key. Nothing was changed.");
        station.Quietly("settings.refreshBackups");
    }

    public void Show(HostView view, Changes changes)
    {
        if (!changes.Any("backups", "backupListUnavailable", "backupListNotice", "preview", "canPersist", "canRestore", "question")) return;
        // While a question about the last restore is open, another one cannot begin.
        bool canPersist = view.Value<bool>("canPersist"), canRestore = view.Value<bool>("canRestore"), isAsking = view.Value<string>("question") is not null;
        preview = view.Value<PreviewLook>("preview");
        BackUpButton.IsEnabled = canPersist;
        OtherFileButton.IsEnabled = canRestore && !isAsking;
        var backups = view.Entries<BackupLook>("backups").ToDictionary(backup => backup.Id);
        rows.Show([.. backups.Keys], (id, row) => row.Show(backups[id], preview?.Id == id, canPersist));
        string? notice = view.Value<string>("backupListNotice");
        ListMessage.Text = notice ?? (view.Value<bool>("backupListUnavailable")
            ? T.Of("無法讀取備份清單。請檢查磁碟和權限後重新整理。", "Can't read the backup list. Check the drive and permissions, then refresh.")
            : T.Of("還沒有備份。可以先備份一份目前的資料。", "No backups yet. You can back up the current data first."));
        ListMessage.Visibility = When(notice is not null || backups.Count == 0);
        Rows.Visibility = When(backups.Count > 0);
        Preview.Visibility = When(preview is not null);
        if (preview is null) return;
        Readable.Visibility = When(preview.Holds is not null);
        Unreadable.Visibility = When(preview.Holds is null);
        UnreadableTitle.Text = T.Of($"無法讀取這份備份：{preview.Problem}", $"This backup can't be read: {preview.Problem}");
        if (preview.Holds is not { } holds) return;
        ReadableTitle.Text = T.Of($"{preview.Title} · 已解密並讀取成功", $"{preview.Title} · decrypted and read");
        var facts = SettingsWords.Facts(holds);
        facts.Add((T.Of("排程", "Schedules"), T.Of($"{holds.Schedules} 個", $"{holds.Schedules}")));
        if (holds.OwnerName.Length > 0) facts.Add((T.Of("你的稱呼", "Your name"), holds.OwnerName));
        Facts.Show(facts);
        RestoreButton.IsEnabled = canRestore && !isAsking;
        BusyText.Visibility = When(!canRestore);
    }

    void OnRefresh(object sender, RoutedEventArgs args) => _ = station.Do("settings.refreshBackups");
    void OnBackUp(object sender, RoutedEventArgs args) => _ = station.Tell(this, "settings.backUp");

    async void OnOtherFile(object sender, RoutedEventArgs args)
    {
        if (await FilePickers.File(this) is { } path) await station.Do("settings.previewFile", new { path });
    }

    async void OnRestore(object sender, RoutedEventArgs args)
    {
        if (preview is not { } chosen) return;
        if (await Dialogs.Confirm(XamlRoot, T.Of($"恢復 {chosen.Title} 的備份？", $"Restore the backup from {chosen.Title}?"),
                T.Of("目前的資料會先自動備份，再換成這份備份的內容。本機備份不含附件，無法修復圖片。成員登入不受影響，專案檔案維持現況。排程與成員閒聊會先暫停。",
                    "Current data is backed up first, then replaced. Local backups do not include attachments and cannot repair pictures. Member sign-ins and project files stay unchanged. Schedules and member chat are paused."),
                T.Of("先備份目前資料，再恢復", "Back up current data, then restore")))
            await station.Tell(this, "settings.restoreBackup", new { id = chosen.Id });
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;
}
