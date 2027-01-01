using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Pages.Projects;
using AIROOM.Desktop.Pages.Settings;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages;

/// <summary>
/// The projects on the left and one of them on the right. The card on top always says what comes
/// next; the three tabs below never change it. The key is a project's id, optionally followed by
/// `/board` or `/reports` and a task whose report is opened; `new` for the form; `older` for the
/// records of the earlier project page.
/// </summary>
public sealed partial class ProjectsPage : HostPage
{
    /// <summary>How close to the end still counts as reading the end.</summary>
    const double NearEnd = 32;

    ProjectState state = null!;
    bool isAtEnd;

    public ProjectsPage() => InitializeComponent();

    protected override string ViewName => "projects";
    bool IsOlder => Target.Key.StartsWith("older");
    bool IsForm => Target.Key == "new";

    protected override void Opened()
    {
        state = new ProjectState(Station);
        RoomItem.Text = T.Of("會議室", "Room");
        BoardItem.Text = T.Of("看板", "Board");
        ReportsItem.Text = T.Of("成員匯報", "Member reports");
        AutomationProperties.SetName(Tabs, T.Of("專案內容", "Project content"));
        Empty.Title = T.Of("請大家一起來", "Bring the team in");
        Empty.Description = T.Of("新增一個專案資料夾、選至少兩位成員，就能進入會議室。", "Add a project folder and at least two members to open its room.");
        (Current.Visibility, Older.Visibility) = (When(!IsOlder), When(IsOlder));
        if (IsOlder) { Older.Open(Station); return; }
        List.Open(Station);
        Header.Open(state);
        state.Limit.ProgressChanged += Header.ShowActivity;
        NextStep.Open(state);
        WriteCard.Open(state);
        Room.Open(state);
        Board.Open(state);
        Reports.Open(state);
        Composer.Open(state);
        Form.Open(Station);
        Composer.Sent += () => { isAtEnd = true; GoToEnd(); };
        Scroller.ViewChanged += (_, _) => isAtEnd = Scroller.ScrollableHeight > 0 && Scroller.VerticalOffset >= Scroller.ScrollableHeight - NearEnd;
        var parts = Target.Key.Split('/');
        Tabs.SelectedItem = parts.ElementAtOrDefault(1) switch { "board" => BoardItem, "reports" => ReportsItem, _ => RoomItem };
        if (Guid.TryParse(parts.ElementAtOrDefault(2), out var task)) Reports.OpenReport(task);
        // The owner may have put a folder back while another page was shown.
        Station.Quietly("projects.lookForInterrupted");
    }

    protected override void Left()
    {
        state.Limit.ProgressChanged -= Header.ShowActivity;
        state.Leave();
    }

    protected override void Show(Changes changes)
    {
        ShowStorage();
        if (IsOlder) { Older.Show(View, changes); return; }
        state.Read(View, changes);
        List.Show(View, changes, state.Project?.Id);
        Detail.Visibility = When(state.Project is not null);
        FormPart.Visibility = When(IsForm);
        Empty.Visibility = When(state.Project is null && !IsForm);
        if (IsForm) Form.Show(state);
        WriteCard.Show();
        if (state.Project is null) return;
        Header.Show();
        NextStep.Visibility = When(state.WriteRecovery is null);
        // Keep the existing controls and unsent opinions while recovery is pending.
        if (state.WriteRecovery is null) NextStep.Show();
        if (changes.Any("messages", "members", "project")) Room.Show(View);
        if (changes.Any("tasks", "members", "maxWaivers")) Board.Show();
        if (changes.Any("tasks", "members", "answers", "project", "isRunning", "canRun")) Reports.Show();
        Composer.Show();
    }

    void ShowStorage()
    {
        var (canRun, canEdit) = (View.Value<bool>("canRun"), View.Value<bool>("canEdit"));
        StorageNotice.Visibility = When(!canRun);
        StorageNotice.Text = canEdit
            ? T.Of("目前只在記憶體中編輯。恢復儲存後，才能執行專案、查看檔案差異或寫回原始資料夾。",
                "Edits are in memory only. Restore saving to run projects, view file changes or write back to the original folder.")
            : T.Of("存檔暫時無法使用。專案執行與寫回已停用，檔案差異暫不顯示。",
                "Storage is unavailable. Project runs and writeback are disabled, and file changes are hidden.");
    }

    void OnTabChosen(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        var chosen = sender.SelectedItem;
        Room.Visibility = Composer.Visibility = When(chosen == RoomItem);
        BoardPart.Visibility = When(chosen == BoardItem);
        ReportsPart.Visibility = When(chosen == ReportsItem);
    }

    /// <summary>Someone who reads the end of the conversation goes on doing so while it grows.</summary>
    void OnContentsSizeChanged(object sender, SizeChangedEventArgs args) { if (isAtEnd && Room.Visibility == Visibility.Visible) GoToEnd(); }

    void GoToEnd() => DispatcherQueue.TryEnqueue(() => Scroller.ChangeView(null, Scroller.ScrollableHeight, null, disableAnimation: true));
}

/// <summary>How the parts of the project page send the owner to another place.</summary>
internal static class ProjectPlaces
{
    public static void OpenProject(this UIElement from, Guid id) => MainWindow.Of(from)?.Open(new SidebarTarget.Project(id));
    /// <summary>`new`, `older` with an id, or empty for the project shown last.</summary>
    public static void OpenProjects(this UIElement from, string key = "") => MainWindow.Of(from)?.Open(new SidebarTarget.Route("projects", key));
}
