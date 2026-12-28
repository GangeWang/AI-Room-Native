using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Settings;

/// <summary>Moving to another computer: everything, attachments included, sealed with a password
/// instead of this account's key.</summary>
public sealed partial class PortablePanel : UserControl
{
    Workstation station = null!;
    ImportLook? import;
    string extension = "airoomexport";
    int minimumPassword;

    public PortablePanel() => InitializeComponent();

    public void Open(Workstation station)
    {
        this.station = station;
        Header.Title = T.Of("搬到另一台電腦：密碼匯出", "Move to Another Computer: Password Export");
        ExportButton.Content = T.Of("匯出加密檔…", "Export…");
        ImportButton.Content = T.Of("從匯出檔匯入…", "Import…");
        About.Text = T.Of("匯出檔包含話題、茶歇室、圓桌、專案、人物卡、記憶、附件與頭像，用你設定的密碼加密（PBKDF2 + AES-256-GCM），不依賴這台電腦的金鑰，所以能在另一台電腦匯入。官方 CLI 的登入憑證與 API 金鑰不包含在內，到新電腦要重新登入。",
            "The export holds topics, lounge, roundtables, projects, member cards, memories, attachments and avatars, sealed with a password you choose (PBKDF2 + AES-256-GCM) instead of this computer's key, so another computer can import it. CLI sign-ins and API keys are never included; sign in again on the new computer.");
        Notice.Text = T.Of("密碼不會被儲存，也無法找回。忘記密碼，這個匯出檔就打不開。", "The password isn't stored and can't be recovered. Without it, the export can't be opened.");
        TakeButton.Content = T.Of("匯入這份資料…", "Import this data…");
        CancelButton.Content = T.Of("取消", "Cancel");
        BusyText.Text = T.Of("有成員正在工作時不能匯入；等工作結束或全部中止後再試。", "Can't import while members are working; wait or stop everything first.");
    }

    public void Show(HostView view, Changes changes)
    {
        if (!changes.Any("import", "canPersist", "canRestore", "question", "exportExtension", "minimumPassword")) return;
        bool canRestore = view.Value<bool>("canRestore"), isAsking = view.Value<string>("question") is not null;
        (extension, minimumPassword) = (view.Value<string>("exportExtension") ?? extension, view.Value<int>("minimumPassword"));
        ExportButton.IsEnabled = view.Value<bool>("canPersist");
        ImportButton.IsEnabled = TakeButton.IsEnabled = canRestore && !isAsking;
        BusyText.Visibility = canRestore ? Visibility.Collapsed : Visibility.Visible;
        import = view.Value<ImportLook>("import");
        Preview.Visibility = import is null ? Visibility.Collapsed : Visibility.Visible;
        if (import is null) return;
        PreviewTitle.Text = T.Of($"{import.Name} · 已解密並讀取成功", $"{import.Name} · decrypted and read");
        var facts = SettingsWords.Facts(import.Holds);
        facts.Insert(0, (T.Of("匯出時間", "Exported"), SettingsWords.Moment(import.ExportedAt)));
        facts.Add((T.Of("附件與頭像", "Attachments"), T.Of($"{import.Attachments} 個", $"{import.Attachments}")));
        if (import.FolderCount > 0)
            facts.Add((T.Of("用到的資料夾", "Folders used"), string.Join("\n", import.Folders.Select(SavedText.Native))
                + (import.FolderCount > import.Folders.Count ? T.Of($"\n…共 {import.FolderCount} 個", $"\n…{import.FolderCount} in all") : "")));
        Facts.Show(facts);
        Caution.Text = (import.MachineSettings == 0 ? "" : T.Of($"檔案裡有 {import.MachineSettings} 個自訂程式路徑或預設工作資料夾，匯入時不會套用。",
                $"The file has {import.MachineSettings} custom program paths or a default work folder; they are not applied. "))
            + T.Of("程式路徑一律以這台電腦為準。只匯入你自己匯出的檔案：話題和專案會沿用上面列出的資料夾。",
                "Program paths always come from this computer. Only import files you exported yourself: topics and projects keep the folders listed above.");
    }

    async void OnExport(object sender, RoutedEventArgs args)
    {
        var asked = DateTime.UtcNow;
        var path = await FilePickers.Save(this, $"AIROOM-{DateTime.Now:yyyy-MM-dd}", T.Of("AI Room 匯出檔", "AI Room export"), "." + extension);
        if (path is null) return;
        string? words = null;
        var done = await new PasswordDialog(T.Of("設定匯出密碼", "Set an Export Password"),
            T.Of($"至少 {minimumPassword} 個字。匯入時要輸入同一組密碼。", $"At least {minimumPassword} characters. You'll need it to import."),
            T.Of("匯出", "Export"), minimumPassword, isNew: true, async password =>
            {
                (var problem, words) = await station.Try("settings.export", new { path, password });
                return problem;
            }).Ask(XamlRoot);
        if (done) { if (words is not null) MainWindow.Of(this)?.Tell(words); }
        else RemoveEmpty(path, asked);
    }

    /// <summary>The file Windows made when the place was chosen, if nothing came into it.</summary>
    static void RemoveEmpty(string path, DateTime asked)
    {
        try
        {
            var file = new FileInfo(path);
            if (file.Exists && file.Length == 0 && file.CreationTimeUtc >= asked) file.Delete();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Log.Write($"empty export {error.Message}"); }
    }

    async void OnOpenExport(object sender, RoutedEventArgs args)
    {
        if (await FilePickers.File(this, "." + extension) is not { } path) return;
        await station.Do("settings.closeExport");
        await new PasswordDialog(T.Of("輸入匯出密碼", "Enter the Export Password"), Path.GetFileName(path), T.Of("解密並預覽", "Decrypt & Preview"),
            minimumPassword, isNew: false, async password => (await station.Try("settings.openExport", new { path, password })).Problem).Ask(XamlRoot);
    }

    async void OnImport(object sender, RoutedEventArgs args)
    {
        if (import is not { } chosen) return;
        if (await Dialogs.Confirm(XamlRoot, T.Of($"匯入 {chosen.Name}？", $"Import {chosen.Name}?"),
                T.Of("目前的資料會先在這台電腦備份，再換成匯出檔的內容；附件會加入這台電腦。排程與成員閒聊會先暫停。",
                    "Current data is backed up on this computer first, then replaced; attachments are added here. Schedules and member chat are paused."),
                T.Of("先備份目前資料，再匯入", "Back up current data, then import")))
            await station.Tell(this, "settings.importExport", new { id = chosen.Id });
    }

    void OnCancel(object sender, RoutedEventArgs args) => _ = station.Do("settings.closeExport");
}
