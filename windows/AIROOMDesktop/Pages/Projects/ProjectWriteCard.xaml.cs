using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>The next step while the project has an unresolved write.
/// An unrelated redraw must not collapse the file list or disturb the owner's drafts.</summary>
public sealed partial class ProjectWriteCard : UserControl
{
    ProjectState state = null!;
    ProjectWritePrompt? shown;
    bool pending;

    public ProjectWriteCard() => InitializeComponent();

    public void Open(ProjectState state)
    {
        this.state = state;
        PausedText.Text = T.Of("這個專案已暫停派工、驗收及刪除。你仍可查看看板和討論內容。",
            "Tasks, acceptance and deletion are paused for this project. The board and discussion remain available.");
        Manual.Content = T.Of("我已手動處理…", "I handled this manually…");
        Reveal.Content = T.Of("在檔案總管顯示", "Show in File Explorer");
        Check.Content = T.Of("重新檢查", "Check again");
        AutomationProperties.SetName(Progress, T.Of("正在核對復原快照", "Checking recovery snapshots"));
    }

    public void Show()
    {
        var notice = state.Project is null ? null : state.WriteRecovery;
        Visibility = When(notice is not null);
        if (!ReferenceEquals(shown, notice))
        {
            shown = notice;
            Affected.IsExpanded = false;
            Files.ItemsSource = null;
            Progress.IsIndeterminate = notice?.Checking == true;
            if (notice is not null) Display(notice);
            else Journal.Text = Problem.Text = "";
        }
        if (notice is null) return;
        Recover.IsEnabled = !pending && notice.Allows(state.Project?.Id, state.CanRun, state.IsBusy, manual: false);
        Manual.IsEnabled = !pending && notice.Allows(state.Project?.Id, state.CanRun, state.IsBusy, manual: true);
        Reveal.IsEnabled = Check.IsEnabled = !pending && notice.Project == state.Project?.Id;
    }

    void Display(ProjectWritePrompt notice)
    {
        Progress.Visibility = When(notice.Checking);
        TitleText.Text = notice.Checking ? T.Of("正在核對復原快照…", "Checking recovery snapshots…")
            : notice.CleanupOnly ? T.Of("檔案已回復，還需清理紀錄", "Files restored, cleanup pending")
            : notice.Number is { } n ? T.Of($"第 {n} 輪寫入中斷", $"Round {n} write interrupted")
            : T.Of("請檢查專案寫入紀錄", "Check the project write record");
        Explanation.Visibility = When(!notice.Checking);
        Explanation.Text = notice.CleanupOnly
            ? T.Of("再試一次只會清理紀錄與快照，會保留原始資料夾中後來的修改。",
                "Retrying only retires the record and snapshots. Later edits to the original folder are safe.")
            : notice.CanRecover
                ? T.Of("部分檔案可能已寫入。回復前會逐一比對檔案，若發現你後來的修改，會停止回復並保留紀錄。",
                    "Some files may already have changed. Each file is checked first. A later edit stops recovery and keeps the record.")
                : T.Of("目前無法安全地自動回復。請先核對原始資料夾、檔案權限及下方紀錄。",
                    "Automatic recovery is unavailable. Check the original folder, permissions and the record below.");
        var count = notice.Paths?.Count ?? 0;
        Affected.Visibility = When(count > 0 && !notice.Checking);
        if (count > 0)
        {
            var label = T.Of($"涉及 {count} 個檔案", count == 1 ? "1 affected file" : $"{count} affected files");
            Affected.Header = label;
            AutomationProperties.SetName(Affected, label);
            AutomationProperties.SetName(Files, label);
            Files.ItemsSource = notice.Paths!.Select(SavedText.Native).ToArray();
        }
        Journal.Visibility = Reveal.Visibility = When(!notice.Checking && !string.IsNullOrWhiteSpace(notice.Journal));
        Journal.Text = SavedText.Native(notice.Journal ?? "");
        AutomationProperties.SetName(Journal, T.Of($"寫入紀錄位置，{Journal.Text}", $"Write record location, {Journal.Text}"));
        Problem.Text = notice.Problem ?? "";
        Problem.Visibility = When(Problem.Text.Length > 0);
        Recover.Content = notice.CleanupOnly ? T.Of("完成清理…", "Finish cleanup…") : T.Of("回復到寫入前…", "Restore previous files…");
        Recover.Visibility = When(!notice.Checking && notice.CanRecover);
        Manual.Visibility = When(!notice.Checking && notice.CanFinishManually);
        Check.Visibility = When(!notice.Checking);
    }

    async void OnRecover(object sender, RoutedEventArgs args) => await Decide(manual: false);
    async void OnManual(object sender, RoutedEventArgs args) => await Decide(manual: true);

    async Task Decide(bool manual)
    {
        if (pending || shown is not { } prompt || state.Project is not { } project || !prompt.Allows(project.Id, state.CanRun, state.IsBusy, manual)) return;
        pending = true;
        Show();
        try
        {
            var (title, note, action) = Question(manual, prompt.CleanupOnly);
            var accepted = await Dialogs.Confirm(XamlRoot, title, $"{project.Title}\n{SavedText.Native(project.Folder)}\n\n{note}", action);
            if (!IsLoaded || !accepted) return;
            var decision = prompt.Confirm(state.WriteRecovery, state.Project?.Id, state.CanRun && IsEnabled, state.IsBusy, manual, accepted);
            if (decision is null)
            {
                state.Station.Refuse(T.Of("專案狀態已變更，請重新檢查紀錄。", "Project state changed. Check the record again."));
                return;
            }
            await state.Station.Do(manual ? "projects.finishManualWrite" : "projects.recoverWrite", decision);
        }
        finally { pending = false; if (IsLoaded) Show(); }
    }

    static (string, string, string) Question(bool manual, bool cleanupOnly)
    {
        if (manual) return (T.Of("確認已手動處理？", "Confirm manual recovery?"),
            T.Of("請先確認原始檔案都已處理。紀錄及復原快照會移到資源回收筒，之後無法再用它們自動回復。這個動作不會修改原始檔案。",
                "Check the original files first. The record and recovery snapshots will move to the Recycle Bin. Automatic recovery will no longer be available. Original files stay untouched."),
            T.Of("封存紀錄", "Archive record"));
        if (cleanupOnly) return (T.Of("完成清理？", "Finish cleanup?"),
            T.Of("檔案已回復。只將剩餘紀錄及快照移到資源回收筒，不會再次修改原始檔案。",
                "Files have been restored. Only the remaining record and snapshots move to the Recycle Bin. Original files stay untouched."),
            T.Of("完成清理", "Finish cleanup"));
        return (T.Of("回復到寫入前？", "Restore files to before the write?"),
            T.Of("回復本次寫入的檔案並保留工作副本。完成後請重新檢查，再決定是否通過。",
                "Restore the files changed by this write and keep the working copy. Review the round again before accepting it."),
            T.Of("回復", "Restore"));
    }

    async void OnReveal(object sender, RoutedEventArgs args)
    {
        if (pending || shown is not { Journal: { } journal } prompt || prompt.Project != state.Project?.Id
            || !ReferenceEquals(prompt, state.WriteRecovery) || SystemFiles.Reveal(journal)) return;
        state.Station.Refuse(T.Of("無法顯示紀錄，請檢查檔案位置及權限。", "Cannot show the record. Check its location and permissions."));
        await Recheck();
    }

    async void OnCheck(object sender, RoutedEventArgs args) => await Recheck();

    async Task Recheck()
    {
        if (pending || shown is not { Checking: false } prompt || prompt.Project != state.Project?.Id) return;
        pending = true;
        Show();
        try { await state.Station.Do("projects.checkWrite", new { prompt.Project, prompt.Ticket }); }
        finally { pending = false; if (IsLoaded) Show(); }
    }

    static Visibility When(bool visible) => visible ? Visibility.Visible : Visibility.Collapsed;
}
