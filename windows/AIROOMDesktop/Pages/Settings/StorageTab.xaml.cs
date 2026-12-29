using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Settings;

/// <summary>資料與備份: the default work folder, the backups and the password export.</summary>
public sealed partial class StorageTab : UserControl
{
    Workstation station = null!;
    SavedText folder = null!;

    public StorageTab()
    {
        InitializeComponent();
        RegisterPropertyChangedCallback(VisibilityProperty, (_, _) => Recycled.SetActive(Visibility == Visibility.Visible));
    }

    public void Open(Workstation station)
    {
        this.station = station;
        folder = new SavedText(FolderBox, Save, isPath: true);
        FolderHeader.Title = T.Of("預設唯讀工作目錄", "Default Read-only Workspace");
        FolderBox.PlaceholderText = T.Of("預設使用 App 私有工作資料夾", "Use private app workspace by default");
        AutomationProperties.SetName(FolderBox, FolderHeader.Title);
        FolderButton.Content = T.Of("選取資料夾…", "Choose Folder…");
        FolderNote.Text = T.Of("任務使用過濾機密檔案的暫存副本；外部 CLI 仍可能讀取使用者有權存取的其他檔案。",
            "Tasks use a sanitized temporary copy, but external CLIs may still read other user-accessible files.");
        Backups.Open(station);
        Portable.Open(station);
        Recycled.Open(station);
        Recycled.SetActive(Visibility == Visibility.Visible);
    }

    public void Show(HostView view, Changes changes)
    {
        if (changes.Any("workspace", "canEdit"))
        {
            var (path, canEdit) = (view.Value<string>("workspace") ?? "", view.Value<bool>("canEdit"));
            FolderBox.IsEnabled = FolderButton.IsEnabled = canEdit;
            folder.Show(path);
            Withheld.Show(station, path, canEdit);
        }
        Backups.Show(view, changes);
        Portable.Show(view, changes);
        Recycled.Show(view);
    }

    Task<string?> Save(string path) => station.Ask<string>("settings.setWorkspace", new { value = path });

    async void OnChooseFolder(object sender, RoutedEventArgs args)
    {
        if (await FilePickers.Folder(this) is { } chosen && await Save(chosen) is { } kept) folder.Show(kept);
    }
}
