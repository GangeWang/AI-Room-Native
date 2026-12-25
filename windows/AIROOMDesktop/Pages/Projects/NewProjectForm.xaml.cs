using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Projects;

/// <summary>A new project: its folder, name, members and how thoroughly they check each other.</summary>
public sealed partial class NewProjectForm : UserControl
{
    Workstation station = null!;
    bool canRun, canEdit, isShown, isCreating;

    public NewProjectForm()
    {
        InitializeComponent();
        Members.Changed += Allow;
    }

    public void Open(Workstation station)
    {
        this.station = station;
        TitleText.Text = T.Of("請大家一起來：新增專案", "New project");
        FolderLabel.Text = T.Of("專案資料夾", "Project folder");
        AutomationProperties.SetName(FolderBox, FolderLabel.Text);
        ChooseButton.Content = T.Of("選取…", "Choose…");
        AutomationProperties.SetName(ChooseButton, T.Of("選取專案資料夾", "Choose the project folder"));
        NameLabel.Text = T.Of("專案名稱", "Name");
        NameBox.PlaceholderText = T.Of("可留空，用資料夾名稱", "Optional; the folder's name is used");
        AutomationProperties.SetName(NameBox, NameLabel.Text);
        MembersLabel.Text = T.Of("參加成員（至少兩位）", "Members (at least two)");
        AutomationProperties.SetName(Members, MembersLabel.Text);
        PromiseText.Text = T.Of("成員可以只讀查看這個資料夾；所有修改都在副本進行，你驗收通過才寫回。",
            "Members may read this folder; all edits happen in copies and are written back only when you accept.");
        CancelButton.Content = T.Of("取消", "Cancel");
        CreateButton.Content = T.Of("進入會議室", "Open room");
        Allow();
    }

    public void Show(ProjectState state)
    {
        (canRun, canEdit) = (state.CanRun, state.CanEdit);
        var looks = state.Members.Select(member => member.Look).ToList();
        // The two members everybody has are chosen at first, as on the Mac.
        Members.Show(station.Art, looks, isShown ? null : looks.Take(2).Select(look => look.Id));
        if (!isShown) Level.Show(state.Levels, "standard");
        isShown = true;
        Withheld.Show(station, FolderBox.Text.Replace('\\', '/'), canEdit);
        Allow();
    }

    void Allow() => CreateButton.IsEnabled = canRun && !isCreating && Members.Chosen.Count >= 2 && !string.IsNullOrWhiteSpace(FolderBox.Text);

    void OnFolderTyped(object sender, TextChangedEventArgs args)
    {
        if (station is null) return;
        Withheld.Show(station, FolderBox.Text.Replace('\\', '/'), canEdit);
        Allow();
    }

    async void OnChoose(object sender, RoutedEventArgs args)
    {
        if (await FilePickers.Folder(this) is { } folder) FolderBox.Text = SavedText.Native(folder);
    }

    void OnCancel(object sender, RoutedEventArgs args) => this.OpenProjects();

    async void OnCreate(object sender, RoutedEventArgs args)
    {
        isCreating = true;
        Allow();
        var made = await station.Ask<CreatedProject>("projects.create",
            new { title = NameBox.Text, folder = FolderBox.Text.Trim().Replace('\\', '/'), members = Members.Chosen, level = Level.Chosen });
        isCreating = false;
        Allow();
        if (made is not null) this.OpenProject(made.Id);
    }
}
