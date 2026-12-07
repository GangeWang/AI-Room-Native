using System.ComponentModel;
using AIROOMApp.Controls;
using AIROOMApp.ViewModels;
using AIROOMApp.Views;
using AIROOMCore;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media.Animation;
using Windows.Graphics;

namespace AIROOMApp;

public sealed partial class MainWindow : Window
{
    MemberID? lastDeskMember;
    bool closingObs;

    public MainWindow()
    {
        InitializeComponent();
        Title = "AI Room Native";
        AppWindow.Resize(new SizeInt32(1120, 760));
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "airoom.ico"));
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(TitleBar);

        ContentFrame.GotFocus += (_, _) => SetEditTarget(FocusManager.GetFocusedElement(ContentFrame.XamlRoot) as TextBox);
        Shell.ActualThemeChanged += (_, _) => UpdateWindowChrome();
        AppWindow.Changed += (_, args) => { if (args.DidPresenterChange) UpdateWindowChrome(); };
        AppWindow.Closing += (window, args) =>
        {
            if (!App.Model.ObsMayOwnOutput && !App.CommandRooms.IsPreparing && !App.CommandWork.IsBusy) return;
            args.Cancel = true;
            _ = CloseWithObsCleanupAsync();
        };
        Shell.Loaded += (_, _) => UpdateWindowChrome();
        var storage = App.Model.StorageAvailable ? "本機資料已加密" : "儲存功能受限";
        StorageIcon.Glyph = App.Model.StorageAvailable ? "\uE72E" : "\uE7BA";
        ToolTipService.SetToolTip(StorageIcon, App.Model.StorageAvailable
            ? "本機資料已加密，機密檔案受保護。"
            : "儲存功能受限，資料不會寫入。");
        AutomationProperties.SetName(StorageIcon, storage);
        var presenceTimer = DispatcherQueue.CreateTimer();
        presenceTimer.Interval = TimeSpan.FromMinutes(5);
        presenceTimer.Tick += (_, _) => UpdateMemberPresence();
        presenceTimer.Start();
        App.Model.PropertyChanged += OnModelPropertyChanged;
        Closed += (_, _) =>
        {
            presenceTimer.Stop();
            App.Model.PropertyChanged -= OnModelPropertyChanged;
            App.StopAll();
        };
        RebuildSidebar();
        NavigateTo("home");
    }

    public async Task CloseWithObsCleanupAsync()
    {
        if (closingObs) return;
        closingObs = true;
        await App.CommandRooms.StopForExitAsync();
        await App.CommandWork.StopForExitAsync();
        if (App.Model.ObsMayOwnOutput) await App.Model.StopObsForExitAsync();
        _ = DispatcherQueue.TryEnqueue(() =>
        {
            try
            {
                if (App.Model.ObsMayOwnOutput)
                {
                    App.Model.StatusMessage = "OBS 輸出尚未停止。請檢查 OBS 連線，再關閉 AI Room。";
                    return;
                }
                Close();
            }
            finally { closingObs = false; }
        });
    }

    void OnModelPropertyChanged(object? sender, PropertyChangedEventArgs args)
    {
        if (args.PropertyName is nameof(WorkbenchModel.MemberIDs) or null)
            DispatcherQueue.TryEnqueue(RebuildSidebar);
        if (args.PropertyName == nameof(WorkbenchModel.FlowVersion))
            DispatcherQueue.TryEnqueue(UpdateSidebarProjects);
        if (args.PropertyName is nameof(WorkbenchModel.AnyBusyAgent) or nameof(WorkbenchModel.TopicsVersion))
            DispatcherQueue.TryEnqueue(UpdateMemberPresence);
        if (args.PropertyName == nameof(WorkbenchModel.QuotaVersion))
            DispatcherQueue.TryEnqueue(UpdateMemberPresence);
        if (args.PropertyName == nameof(WorkbenchModel.RoomsVersion))
            DispatcherQueue.TryEnqueue(UpdateLiveBadge);
        if (args.PropertyName is nameof(WorkbenchModel.AttentionCount) or null)
            DispatcherQueue.TryEnqueue(UpdateAttentionCount);
        if (args.PropertyName is nameof(WorkbenchModel.StatusMessage) or null)
        {
            DispatcherQueue.TryEnqueue(() =>
            {
                if (App.Model.StatusMessage is not { Length: > 0 } message) return;
                StatusBanner.Title = message;
                StatusBanner.IsOpen = true;
                App.Model.StatusMessage = null;
            });
        }
    }

    public void BringToFront()
    {
        Activate();
        AppWindow.Show();
    }

    public void NavigateToMember(MemberID member)
    {
        if (Equals(sidebarSelection, member) && ContentFrame.Content is WorkstationPage) return;
        lastDeskMember = member;
        SelectSidebar(member);
        OpenPage(typeof(WorkstationPage), App.Model.MemberName(member), member.RawValue);
    }

    public void NavigateTo(string tag)
    {
        if (tag == "workstation" && memberRows.Count > 0)
        {
            var member = lastDeskMember is { } previous && memberRows.ContainsKey(previous)
                ? previous : memberRows.Keys.First();
            NavigateToMember(member);
            return;
        }
        if (routeRows.TryGetValue(tag, out var row))
        {
            if (Equals(sidebarSelection, tag) && ContentFrame.Content is not null) return;
            SelectSidebar(tag);
            OpenRoute(tag, row.Title);
        }
    }

    public void NavigateToProfile(MemberID member)
    {
        SelectSidebar("members");
        OpenPage(typeof(MembersPage), "成員管理", member.RawValue);
    }

    internal void OpenAttention(AttentionTarget target)
    {
        if (target.Room is { } room)
        {
            if (App.Model.LiveConfig().RoomID == room) NavigateTo("live");
            else
            {
                App.Model.SelectRoom(room);
                NavigateTo("lounge");
            }
        }
        else if (target.Roundtable is { } topic)
        {
            App.Model.SelectedRoundtableID = topic;
            NavigateTo("roundtable");
        }
        else if (target.Project is { } project) NavigateToProject(project);
        else if (target.MemberCard is { } member) NavigateToProfile(member);
        else if (target.Settings) NavigateTo("settings");
    }

    void OpenRoute(string tag, string title)
    {
        OpenPage(tag switch
        {
            "home" => typeof(DashboardPage),
            "lounge" => typeof(LoungePage),
            "quotas" => typeof(QuotasPage),
            "roundtable" => typeof(RoundtablePage),
            "command-rooms" => typeof(CommandRoomsPage),
            "projects" => typeof(ProjectsPage),
            "automation" => typeof(AutomationPage),
            "live" => typeof(LiveStagePage),
            "attention" => typeof(AttentionPage),
            "members" => typeof(MembersPage),
            "settings" => typeof(SettingsPage),
            _ => typeof(WorkstationPage),
        }, title);
    }

    void OpenPage(Type page, string title, object? parameter = null)
    {
        TitleText.Text = title;
        SetEditTarget(null);
        ContentFrame.Padding = page == typeof(QuotasPage) || page == typeof(AutomationPage)
            ? (Thickness)Application.Current.Resources["StudioPagePadding"] : new Thickness(0);
        var hasPreviousPage = ContentFrame.Content is not null;
        NavigationTransitionInfo transition = hasPreviousPage && StudioMotion.Enabled
            ? new EntranceNavigationTransitionInfo()
            : new SuppressNavigationTransitionInfo();
        ContentFrame.Navigate(page, parameter, transition);
        PageToolbar.Content = (ContentFrame.Content as LiveStagePage)?.PageTabs;
        NewTopicCommand.IsEnabled = ContentFrame.Content is LoungePage
            || ContentFrame.Content is WorkstationPage { CanOpenTopic: true };
    }

    void OnStopAll(object sender, RoutedEventArgs e)
    {
        App.StopAll();
        Services.Notifier.Post("AIROOM", "已中止所有執行中的工作。");
    }
}
