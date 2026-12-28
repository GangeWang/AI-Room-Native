using System.Globalization;
using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Settings;

/// <summary>One backup in the list.</summary>
public sealed partial class BackupRow : UserControl
{
    readonly Workstation station;
    BackupLook? backup;

    public BackupRow(Workstation station)
    {
        this.station = station;
        InitializeComponent();
        PreviewButton.Content = T.Of("預覽", "Preview");
        UnverifiedText.Text = T.Of("未驗證的原始副本", "Unverified raw copy");
        ToolTipService.SetToolTip(DeleteButton, T.Of("刪除這份備份", "Delete this backup"));
    }

    public void Show(BackupLook backup, bool isSelected, bool canDelete)
    {
        this.backup = backup;
        DateText.Text = backup.Title;
        DetailText.Text = (backup.IsBeforeRestore ? T.Of("恢復前自動備份", "Automatic, before a restore") : T.Of("手動備份", "Manual")) + " · " + Size(backup.Bytes);
        Unverified.Visibility = backup.IsUnverified ? Visibility.Visible : Visibility.Collapsed;
        Selected.Visibility = isSelected ? Visibility.Visible : Visibility.Collapsed;
        DeleteButton.IsEnabled = canDelete;
        AutomationProperties.SetName(PreviewButton, T.Of($"預覽 {backup.Title} 的備份", $"Preview the backup from {backup.Title}"));
        AutomationProperties.SetName(DeleteButton, T.Of($"刪除 {backup.Title} 的備份", $"Delete the backup from {backup.Title}"));
    }

    static string Size(long bytes) => bytes < 1024 * 1024
        ? $"{Math.Max(1, Math.Round(bytes / 1024d)).ToString("N0", CultureInfo.CurrentCulture)} KB"
        : $"{(bytes / 1048576d).ToString("N1", CultureInfo.CurrentCulture)} MB";

    void OnPreview(object sender, RoutedEventArgs args) => _ = station.Do("settings.previewBackup", new { id = backup!.Id });

    async void OnDelete(object sender, RoutedEventArgs args)
    {
        var id = backup!.Id;
        if (await Dialogs.Confirm(XamlRoot, T.Of($"刪除 {backup.Title} 的備份？", "Delete this backup?"),
                T.Of("刪除後無法復原。目前的資料不受影響。", "This can't be undone. The current data is not affected."), T.Of("刪除備份", "Delete backup")))
            await station.Tell(this, "settings.deleteBackup", new { id });
    }
}
