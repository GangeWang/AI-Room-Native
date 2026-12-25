using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>Records of the earlier project page, where one member works on one task in a copy.</summary>
public sealed partial class OlderProjectsView : UserControl
{
    Workstation station = null!;
    bool canRun, canEdit;

    public OlderProjectsView() => InitializeComponent();

    public void Open(Workstation station)
    {
        this.station = station;
        BackText.Text = T.Of("回到專案", "Back to projects");
        AutomationProperties.SetName(BackButton, BackText.Text);
        Heading.Text = T.Of("舊版專案紀錄", "Older projects");
        IntroText.Text = T.Of("先在副本執行，逐檔驗收後才能寫回原資料夾。", "Run in a copy first. Review changes before applying them to the original folder.");
        NameBox.PlaceholderText = T.Of("專案名稱", "Project Name");
        AutomationProperties.SetName(NameBox, NameBox.PlaceholderText);
        FolderBox.PlaceholderText = T.Of("原始資料夾", "Original Folder");
        AutomationProperties.SetName(FolderBox, FolderBox.PlaceholderText);
        ChooseButton.Content = T.Of("選取", "Browse");
        CreateButton.Content = T.Of("建立專案", "Create Project");
        AutomationProperties.SetName(Rows, Heading.Text);
        Empty.Title = T.Of("選擇或建立專案", "Select or Create a Project");
        Empty.Description = T.Of("建立專案後，輸入需求即可在獨立副本執行。", "Create a project, enter a task, and run it in an isolated working copy.");
        Record.Open(station);
        Allow();
    }

    public void Show(HostView view, Changes changes)
    {
        (canRun, canEdit) = (view.Value<bool>("canRun"), view.Value<bool>("canEdit"));
        Allow();
        var project = view.Value<OlderProject>("older");
        if (changes.Any("olderProjects", "older"))
            Rows.ItemsSource = view.Entries<OlderRow>("olderProjects").Select(row => new ProjectListRow(row.Id, row.Title, row.Phase, row.Id == project?.Id)).ToList();
        RecordPart.Visibility = project is null ? Visibility.Collapsed : Visibility.Visible;
        Empty.Visibility = project is null ? Visibility.Visible : Visibility.Collapsed;
        if (project is not null) Record.Show(view, project);
    }

    void Allow() => CreateButton.IsEnabled = canRun && !string.IsNullOrWhiteSpace(NameBox.Text) && !string.IsNullOrWhiteSpace(FolderBox.Text);

    void OnTyped(object sender, TextChangedEventArgs args)
    {
        if (station is null) return;
        Withheld.Show(station, FolderBox.Text.Replace('\\', '/'), canEdit);
        Allow();
    }

    async void OnChoose(object sender, RoutedEventArgs args)
    {
        if (await FilePickers.Folder(this) is { } folder) FolderBox.Text = SavedText.Native(folder);
    }

    async void OnCreate(object sender, RoutedEventArgs args)
    {
        if (await station.Ask<CreatedProject>("projects.older.create", new { title = NameBox.Text, folder = FolderBox.Text.Trim().Replace('\\', '/') }) is { } made) OpenOne(made.Id);
    }

    void OnOpen(object sender, ItemClickEventArgs args) => OpenOne(((ProjectListRow)args.ClickedItem).Id);
    void OnBack(object sender, RoutedEventArgs args) => this.OpenProjects();
    void OpenOne(Guid id) => this.OpenProjects($"older/{id}");
}
