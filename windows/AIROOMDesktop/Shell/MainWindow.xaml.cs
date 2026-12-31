using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Pages;
using AIROOM.Desktop.Pages.Settings;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Windows.Graphics;

namespace AIROOM.Desktop.Shell;

public sealed partial class MainWindow : Window
{
    /// <summary>The page behind every sidebar row.</summary>
    static readonly Dictionary<string, Type> Routes = new()
    {
        ["attention"] = typeof(AttentionPage),
        ["home"] = typeof(HomePage),
        ["quotas"] = typeof(QuotasPage),
        ["settings"] = typeof(SettingsPage),
        ["members"] = typeof(MembersPage),
        ["desk"] = typeof(DeskPage),
        ["lounge"] = typeof(LoungePage),
        ["schedules"] = typeof(SchedulesPage),
        ["roundtable"] = typeof(RoundtablePage),
        ["projects"] = typeof(ProjectsPage),
        ["command-rooms"] = typeof(CommandRoomsPage),
        ["live"] = typeof(LivePage),
    };

    static readonly Dictionary<XamlRoot, MainWindow> Windows = [];

    readonly Workstation station;
    readonly Preferences preferences;
    readonly ShellSidebar sidebar;
    readonly QuickNavigation quickNavigation;
    readonly FullScreenToggle fullScreen;
    readonly Windows.UI.ViewManagement.AccessibilitySettings accessibility = new();
    readonly StartView start;
    SidebarTarget? shown;
    bool isLeaving, isAsking;

    /// <summary>The window an element is in.</summary>
    internal static MainWindow? Of(UIElement element) => element.XamlRoot is { } root ? Windows.GetValueOrDefault(root) : null;

    public MainWindow(Workstation station, Preferences preferences)
    {
        this.station = station;
        this.preferences = preferences;
        InitializeComponent();
        Title = "AI Room";
        // AppWindow counts screen pixels, so 1120 x 760 has to grow with the display scale.
        var scale = GetDpiForWindow(WinRT.Interop.WindowNative.GetWindowHandle(this)) / 96.0;
        AppWindow.Resize(new SizeInt32((int)(1120 * scale), (int)(760 * scale)));
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "Assets", "airoom.ico"));
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(AppTitleBar);
        // Caption buttons as tall as the bar, so they line up with the search field.
        AppWindow.TitleBar.PreferredHeightOption = Microsoft.UI.Windowing.TitleBarHeightOption.Tall;
        fullScreen = new FullScreenToggle(AppWindow, new FullScreenFocus(this, Root));
        sidebar = new ShellSidebar(Nav, station);
        sidebar.Chosen += Open;
        sidebar.ProfileRequested += id => Open(new SidebarTarget.Route("members", id));
        sidebar.NewProjectRequested += () => Open(new SidebarTarget.Route("projects", "new"));
        sidebar.StopAllRequested += () => _ = station.Do("stopAll");
        quickNavigation = new QuickNavigation(QuickNavigationBox, () => sidebar.Choices);
        quickNavigation.Chosen += Open;
        StartHolder.Content = start = new StartView(station);
        start.RegisterPropertyChangedCallback(UIElement.VisibilityProperty, (_, _) => QueueInitialFocus());

        AppWindow.Closing += OnClosing;
        // The first time each day a member may greet in the lounge.
        Activated += (_, args) => { if (args.WindowActivationState != WindowActivationState.Deactivated && station.IsOpen) station.Quietly("lounge.windowOpened"); };
        Root.Loaded += (_, _) => { Windows[Root.XamlRoot] = this; PaintCaption(); QueueInitialFocus(); };
        Root.ActualThemeChanged += (_, _) => PaintCaption();
        Root.SizeChanged += (_, args) =>
        {
            var narrow = args.NewSize.Width < 820;
            if (narrowSearch == narrow) return;
            narrowSearch = narrow;
            ShowSearchHint();
        };
        // HighContrastChanged cannot be subscribed to by every unpackaged desktop process.
        Activated += (_, args) =>
        {
            if (Root.IsLoaded) PaintCaption();
            if (args.WindowActivationState != WindowActivationState.Deactivated) QueueInitialFocus();
        };
        Closed += (_, _) => { foreach (var root in Windows.Where(pair => pair.Value == this).Select(pair => pair.Key).ToArray()) Windows.Remove(root); };
        preferences.Changed += () => { Root.RequestedTheme = preferences.ElementTheme; PaintCaption(); };
        Root.RequestedTheme = preferences.ElementTheme;
        station.Refused += Warn;
        station.Told += Tell;
        station.Shell.Changed += _ => Update();
        NewVersion.Follow(station);
        _ = new RestoreQuestion(this, Root, station);
        Name();
    }

    /// <summary>For pages that change how the window looks.</summary>
    internal Preferences Preferences => preferences;

    public void BringToFront()
    {
        AppWindow.Show();
        Activate();
    }

    void Update()
    {
        if (!station.Shell.IsCurrent) return;
        var english = T.English;
        var repair = station.Shell.Value<string>("attachmentRepairNotice");
        if (sidebar.Update(repair)) quickNavigation.UpdateChoices();
        // A rename must not navigate away from the current editor.
        if (shown is SidebarTarget.Member member && AppTitleBar.Subtitle != sidebar.TitleOf(member))
            AppTitleBar.Subtitle = sidebar.TitleOf(member);
        if (english != wasEnglish)
        {
            // Pages write their words when they open.
            Name();
            NewVersion.Update();
            if (shown is { } place) Show(place);
        }
        ShowStorage(station.Shell.Value<string>("storage"));
        // Transient success or error messages must not replace this warning.
        AttachmentRepair.Message = repair ?? "";
        AttachmentRepair.IsOpen = !string.IsNullOrEmpty(repair);
        if (shown is null && station.IsOpen)
        {
            Open(new SidebarTarget.Route("home"));
            QueueInitialFocus();
        }
    }
    bool wasEnglish, initialFocusSet, narrowSearch;

    // The startup overlay can disappear with the only focused element. Give
    // the first Tab and window shortcuts a target, without moving an active caret.
    void QueueInitialFocus()
    {
        if (initialFocusSet || start.Visibility != Visibility.Collapsed) return;
        DispatcherQueue.TryEnqueue(() =>
        {
            if (initialFocusSet || !Root.IsLoaded || start.Visibility != Visibility.Collapsed ||
                Nav.SelectedItem is not NavigationViewItem item) return;
            if (!item.IsLoaded)
            {
                item.Loaded -= OnInitialItemLoaded;
                item.Loaded += OnInitialItemLoaded;
                return;
            }
            if (FocusManager.GetFocusedElement(Root.XamlRoot) is FrameworkElement { IsLoaded: true } focused)
            {
                // Preserve an editor or dialog the owner reached during startup.
                DependencyObject? parent = focused;
                while (parent is not null && parent != start) parent = VisualTreeHelper.GetParent(parent);
                if (parent is null) { initialFocusSet = true; return; }
            }
            initialFocusSet = item.Focus(FocusState.Programmatic);
        });
    }

    void OnInitialItemLoaded(object sender, RoutedEventArgs args)
    {
        ((NavigationViewItem)sender).Loaded -= OnInitialItemLoaded;
        QueueInitialFocus();
    }

    /// <summary>The words of the frame itself.</summary>
    void Name()
    {
        // Remember what was drawn, including before the first shell snapshot.
        wasEnglish = T.English;
        ShowSearchHint();
        quickNavigation.NameEditor();
        AutomationProperties.SetName(MoreButton, T.Of("更多", "More"));
        ToolTipService.SetToolTip(MoreButton, T.Of("更多", "More"));
        HelpCommand.Text = T.Of("使用說明", "Help");
    }

    void ShowSearchHint()
    {
        QuickNavigationBox.Width = narrowSearch ? 184 : 320;
        QuickNavigationBox.PlaceholderText = narrowSearch
            ? T.Of("快速導覽（Ctrl+K）", "Go to (Ctrl+K)")
            : T.Of("前往頁面、成員或專案（Ctrl+K）", "Go to a page, member or project (Ctrl+K)");
    }

    void PaintCaption()
    {
        if (!Root.IsLoaded || !Microsoft.UI.Windowing.AppWindowTitleBar.IsCustomizationSupported()) return;
        // A per-window theme can be the opposite of the system theme. Let
        // Windows choose all caption colors when the owner uses high contrast.
        var bar = AppWindow.TitleBar;
        var useSystem = accessibility.HighContrast || Root.RequestedTheme == ElementTheme.Default;
        bar.ButtonForegroundColor = useSystem ? null : StudioTheme.Color(Root, "StudioInkColor");
        bar.ButtonInactiveForegroundColor = useSystem ? null : StudioTheme.Color(Root, "StudioMutedColor");
        bar.ButtonHoverForegroundColor = bar.ButtonPressedForegroundColor = bar.ButtonForegroundColor;
        bar.ButtonHoverBackgroundColor = useSystem ? null : StudioTheme.Color(Root, "StudioElevatedHoverColor");
        bar.ButtonPressedBackgroundColor = useSystem ? null : StudioTheme.Color(Root, "StudioElevatedPressedColor");
    }

    void ShowStorage(string? storage)
    {
        var words = storage switch
        {
            "saved" => T.Of("本機資料已加密，每次變更都會存檔。", "Your data is encrypted on this computer, and every change is saved."),
            "memoryOnly" => T.Of("目前沒有存檔。關掉 App 後，這次的變更會消失。", "Nothing is being saved. Changes are lost when you close the app."),
            "unavailable" when station.Shell.Value<string>("loadError") is { Length: > 0 } reason => reason,
            _ => T.Of("資料沒有打開，現在不能修改。", "The data is not open, so nothing can be changed."),
        };
        StorageIcon.Glyph = storage == "saved" ? "\uE72E" : "\uE7BA";
        ToolTipService.SetToolTip(StorageIcon, words);
        AutomationProperties.SetName(StorageIcon, words);
    }

    /// <summary>Something did not work. Stays until the owner closes it or the next one comes.</summary>
    public void Warn(string words) => Say(words, InfoBarSeverity.Warning);

    /// <summary>Something the owner asked for is done, and there is more to say than the page shows.</summary>
    public void Tell(string words) => Say(words, InfoBarSeverity.Success);

    void Say(string words, InfoBarSeverity severity)
    {
        Banner.Severity = severity;
        Banner.Title = words;
        Banner.IsOpen = true;
    }

    public void Open(SidebarTarget target)
    {
        if (target is SidebarTarget.Route { Tag: "workstation" }) target = sidebar.FirstMember is { } first ? new SidebarTarget.Member(first) : new SidebarTarget.Route("members");
        if (target == shown && ContentFrame.Content is not null) return;
        Show(target);
    }

    void Show(SidebarTarget target)
    {
        shown = target;
        sidebar.Select(target is SidebarTarget.Route { Key.Length: > 0 } route ? route with { Key = "" } : target);
        AppTitleBar.Subtitle = sidebar.TitleOf(target);
        var (tag, key) = target switch
        {
            SidebarTarget.Member member => ("desk", member.Id),
            SidebarTarget.Project project => ("projects", project.Id.ToString()),
            SidebarTarget.Route place => (place.Tag, place.Key),
            _ => ("home", ""),
        };
        // A detached or hidden frame has no visible entrance to animate. Its
        // compositor can otherwise keep the outgoing page until the next draw.
        NavigationTransitionInfo transition = ContentFrame.Content is not null && AppWindow.IsVisible && StudioMotion.Enabled
            ? new EntranceNavigationTransitionInfo() : new SuppressNavigationTransitionInfo();
        ContentFrame.Navigate(Routes[tag], new PageTarget(station, key), transition);
        // Every page starts where it was opened, and the way back is the sidebar.
        ContentFrame.BackStack.Clear();
    }

    async void OnClosing(Microsoft.UI.Windowing.AppWindow sender, Microsoft.UI.Windowing.AppWindowClosingEventArgs args)
    {
        if (isLeaving) return;
        args.Cancel = true;
        if (isAsking) return;
        isAsking = true;
        try { await Leave(); } finally { isAsking = false; }
    }

    async Task Leave()
    {
        if (ContentFrame.Content is HostPage page) await page.Flush();
        string? reason;
        try { reason = await station.Host.Quit(); }
        catch (Client.HostException) { reason = Client.HostException.Gone; }
        if (KeepForShow(reason)) return;
        if (reason is not null)
        {
            var words = reason switch
            {
                Client.HostException.Gone => T.Of("核心已中斷，無法確認變更是否存檔。可以先取消關閉，等核心重新連線。",
                    "The core stopped before saving could be confirmed. Cancel to wait for reconnection."),
                "memoryOnly" => T.Of("目前沒有存檔，關掉後這次的變更會消失。", "Nothing is being saved. This session's changes are lost when you close."),
                "restoreQuestion" => T.Of("還有一個恢復備份的問題等你回答，這次的變更會消失。", "A question about restoring a backup is still open. This session's changes will be lost."),
                _ => T.Of("最後一次存檔失敗，還沒存進去的變更會消失。", "The last save failed. Changes that were not saved will be lost."),
            };
            // Behind another dialog this question would wait unseen, and the window would seem stuck.
            Dialogs.Interrupt();
            if (!await Dialogs.Confirm(Root.XamlRoot, T.Of("要關掉 AI Room 嗎？", "Close AI Room?"), words, T.Of("關掉", "Close"))) return;
            try { if (KeepForShow(await station.Host.Quit(force: true))) return; }
            catch (Client.HostException) { return; }
        }
        isLeaving = true;
        Close();
    }

    bool KeepForShow(string? reason)
    {
        if (reason is not ("liveActive" or "obsPending")) return false;
        Open(new SidebarTarget.Route("live"));
        Warn(reason == "liveActive"
            ? T.Of("直播仍在進行中。請先停止直播，再關閉 AI Room。", "Stop the show before closing AI Room.")
            : T.Of("請先確認 OBS 已停止輸出，再關閉 AI Room。", "Check that OBS has stopped its outputs before closing AI Room."));
        return true;
    }

    void OnPaneToggleRequested(TitleBar sender, object args) => Nav.IsPaneOpen = !Nav.IsPaneOpen;
    void OnMoreOpening(object? sender, object args) =>
        FullScreenCommand.Text = fullScreen.IsOn ? T.Of("離開全螢幕", "Exit Full Screen") : T.Of("全螢幕", "Full Screen");
    void OnToggleFullScreen(object sender, RoutedEventArgs args) => fullScreen.Toggle();
    void OnFullScreenKey(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args) { fullScreen.Toggle(); args.Handled = true; }
    void OnQuickNavigationKey(KeyboardAccelerator sender, KeyboardAcceleratorInvokedEventArgs args) { quickNavigation.Focus(); args.Handled = true; }
    async void OnOpenHelp(object sender, RoutedEventArgs args) =>
        await global::Windows.System.Launcher.LaunchUriAsync(new Uri("https://github.com/GangeWang/AI-Room-Native#readme"));

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    static extern uint GetDpiForWindow(nint window);
}
