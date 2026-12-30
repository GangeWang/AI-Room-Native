using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>The result of a round: its report, every changed file before and after, and the decision.</summary>
public sealed partial class AcceptanceCard : UserControl
{
    readonly ProjectDraft opinion;
    ProjectState state = null!;
    RoundResult? shown;
    bool returning, accepting;

    public AcceptanceCard()
    {
        InitializeComponent();
        opinion = new ProjectDraft(OpinionBox, "return opinion");
        opinion.Changed += Allow;
    }

    public void Open(ProjectState state)
    {
        this.state = state;
        opinion.WatchComposition(Allow);
        OpinionBox.PlaceholderText = T.Of("駁回意見：哪裡要改", "What needs to change");
        AutomationProperties.SetName(OpinionBox, OpinionBox.PlaceholderText);
        ReturnButton.Content = T.Of("駁回", "Return");
    }

    public void Show()
    {
        if (state.Project is not { } project || state.Result is not { } result) return;
        opinion.Open(project.Id);
        Allow();
        if (shown is not null && result with { Files = shown.Files } == shown && result.Files.SequenceEqual(shown.Files)) return;
        var hasNewReport = result.Report != shown?.Report;
        shown = result;
        TitleText.Text = result.IsOpen ? T.Of($"下一步：查看第 {result.Number} 輪成品並驗收", $"Next: review round {result.Number} and accept")
            : result.Count == 0 ? T.Of($"第 {result.Number} 輪已通過", $"Round {result.Number} is accepted")
            : T.Of($"第 {result.Number} 輪已通過，檔案已寫進專案資料夾", $"Round {result.Number} is accepted and its files are in the project folder");
        // The core writes the files first and asks the lead for the summary afterwards.
        var status = result.FileStatus;
        AcceptButton.Content = status.NeedsRead ? T.Of("重新讀取變更", "Retry reading changes")
            : result.RemainingTasks > 0 ? T.Of("先做完剩下的任務", "Finish the remaining tasks") : T.Of("通過", "Accept");
        PromiseText.Visibility = When(!status.NeedsRead);
        PromiseText.Text = result.RemainingTasks > 0
            ? T.Of($"這一輪還有 {result.RemainingTasks} 項任務沒做。做完會重新寫報告，再由你驗收。",
                $"{result.RemainingTasks} tasks remain in this round. Review the new report after they finish.")
            : result.IsOpen ? T.Of("通過後才會寫進你的專案資料夾；寫入前會檢查衝突。", "Only a pass writes into your project folder, after a conflict check.")
            : T.Of("接著由負責人寫整段工作總結。如果上面沒有顯示正在寫，表示總結沒有寫成；檔案不受影響。",
                "The lead writes the work summary next. If nothing says so above, the summary was not finished; the files are not affected.");
        FilesTitle.Text = result.IsOpen ? T.Of("改動的檔案（點一下看前後對比）：", "Changed files (click to compare):") : T.Of("改動的檔案：", "Changed files:");
        if (hasNewReport)
        {
            ReportText.Inlines.Clear();
            ReportText.Inlines.Add(RichText.Render(result.Report));
        }
        Files.Children.Clear();
        foreach (var file in result.Files)
        {
            var row = ChangeReview.Row(file, Compare);
            // The copy to compare with is gone once the files were written.
            row.IsEnabled = result.IsOpen;
            Files.Children.Add(row);
        }
        if (result.Count > result.Files.Count)
        {
            var more = ProjectTexts.Caption($"… +{result.Count - result.Files.Count}");
            more.Margin = new Thickness(8, 2, 0, 0);
            Files.Children.Add(more);
        }
        FilesTitle.Visibility = FilesPart.Visibility = When(status.ShowsFiles);
        NoFilesText.Text = status.Notice;
        NoFilesText.Visibility = When(!status.ShowsFiles);
        Decision.Visibility = When(result.IsOpen);
    }

    void Allow()
    {
        AcceptButton.IsEnabled = !accepting && !returning && state.CanRun && !state.IsBusy
            && (state.Result?.FileStatus.NeedsRead == true || state.Result?.RemainingTasks == 0 || state.Project?.CanContinue == true);
        ReturnButton.IsEnabled = CanReturn;
    }

    bool CanReturn => !accepting && state.HasCurrentView && state.CanRun && state.CanEdit && !state.IsBusy && state.WriteRecovery is null
        && state.Result is { IsOpen: true, FileStatus.NeedsRead: false } && !returning && !opinion.IsComposing && !opinion.IsEmpty
        && state.Project is { Step: "acceptance" } project && opinion.LiveEdit?.Project == project.Id;

    async void Compare(ChangedFile file)
    {
        if (await state.Ask<FileSides>("preview", project => new { project, path = file.Path }) is { } sides)
            await ChangeDialogs.ShowSides(XamlRoot, file.Path, sides.Before, sides.After);
    }

    /// <summary>The list is read again for the question, and the host writes only if it is still the same.</summary>
    async void OnAccept(object sender, RoutedEventArgs args)
    {
        if (accepting || returning || state.Result is not { } result || state.Project is not { } asked || state.WriteRecovery is not null) return;
        if (result.FileStatus.NeedsRead)
        {
            accepting = true;
            Allow();
            try { await state.Ask<List<ChangedFile>>("changes", project => new { project }); }
            finally { accepting = false; if (IsLoaded) Allow(); }
            return;
        }
        if (result.RemainingTasks > 0)
        {
            await RoundReopeningDialog.Resume(state, XamlRoot);
            return;
        }
        accepting = true;
        Allow();
        try
        {
            var previousOpinion = opinion.Current;
            if (await state.Ask<List<ChangedFile>>("changes", project => new { project }) is not { } files) return;
            bool StillWaiting() => IsLoaded && state.HasCurrentView && state.CanRun && !state.IsBusy && state.WriteRecovery is null
                && state.Project?.Id == asked.Id && ReferenceEquals(state.Result, result);
            if (!StillWaiting() || !await WriteQuestion.Ask(XamlRoot, T.Of($"通過第 {result.Number} 輪？", $"Accept round {result.Number}?"),
                asked.Folder, files, T.Of("通過並寫入", "Accept and write"))) return;
            var list = files.Select(file => new { path = file.Path, kind = file.Kind }).ToArray();
            var answer = await WriteSelection.Run(StillWaiting,
                confirmation => state.Ask<WriteSelection.Reply>("acceptReviewed", project => new { project, files = list, confirmation }),
                question => ChangeDialogs.KeepOriginals(XamlRoot, question));
            if (answer != null)
            {
                opinion.ClearIfUnchanged(previousOpinion);
                if (answer.Notice is { Length: > 0 } words) state.Station.Tell(words);
            }
        }
        finally { accepting = false; if (IsLoaded) Allow(); }
    }

    void OnReturn(object sender, RoutedEventArgs args) => Return();
    async void Return()
    {
        if (!IsLoaded || !ReturnButton.IsEnabled || !CanReturn) return;
        returning = true;
        Allow();
        try { await opinion.Submit(text => RoundReopeningDialog.Return(state, XamlRoot, text)); }
        finally { returning = false; if (IsLoaded) Allow(); }
    }

    static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;
}

/// <summary>Asks before files are written into the owner's own folder, with every one of them named.</summary>
internal static class WriteQuestion
{
    public static async Task<bool> Ask(XamlRoot root, string title, string folder, IReadOnlyList<ChangedFile> files, string action)
    {
        var list = new StackPanel { Spacing = 2 };
        // A dialog with thousands of lines would take long to open; nobody reads past these.
        foreach (var file in files.Take(500)) list.Children.Add(ProjectTexts.Caption($"{file.KindName}　{file.Path}"));
        if (files.Count > 500) list.Children.Add(ProjectTexts.Caption($"… +{files.Count - 500}"));
        var content = new StackPanel
        {
            Spacing = 10, MaxWidth = 480,
            Children =
            {
                ProjectTexts.Of("StudioBody", files.Count == 0
                    ? T.Of("這一輪沒有檔案改動，不會寫入任何檔案。", "There are no file changes, so nothing is written.")
                    : T.Of($"這 {files.Count} 個檔案的改動會寫進 {SavedText.Native(folder)}。寫入前會檢查衝突；有衝突就一個都不寫。",
                        $"The changes to these {files.Count} files are written to {SavedText.Native(folder)}. Conflicts are checked first; if there is one, nothing is written.")),
            },
        };
        if (files.Count > 0) content.Children.Add(new Border { Style = (Style)Application.Current.Resources["StudioWell"], Child = new ScrollViewer { MaxHeight = 240, Content = list } });
        var dialog = new ContentDialog
        {
            Title = title, Content = content, PrimaryButtonText = action, CloseButtonText = T.Of("取消", "Cancel"), DefaultButton = ContentDialogButton.Close,
        };
        return await Dialogs.Show(dialog, root) == ContentDialogResult.Primary;
    }
}
