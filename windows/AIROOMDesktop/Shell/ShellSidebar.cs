using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Shell;

/// <summary>
/// The rows of the system NavigationView: places, members and projects. The system draws
/// selection, focus and the compact pane; this type decides which rows there are and keeps
/// their status current. It never opens a page; it reports what was chosen.
/// </summary>
internal sealed class ShellSidebar
{
    sealed record MemberRow(NavigationViewItem Item, StudioAvatar Avatar, TextBlock Name, TextBlock Status)
    {
        public ShellMember? Shown { get; set; }
    }

    readonly NavigationView view;
    readonly Workstation station;
    readonly SidebarAvatars avatars;
    readonly Dictionary<string, (NavigationViewItem Item, string Title)> routes = [];
    readonly Dictionary<string, MemberRow> members = [];
    readonly Dictionary<Guid, (NavigationViewItem Item, string Title)> projects = [];
    SidebarTarget? selection;
    NavigationViewItem? newProject;
    string built = "";
    bool handling;

    public event Action<SidebarTarget>? Chosen;
    public event Action<string>? ProfileRequested;
    public event Action? NewProjectRequested;
    public event Action? StopAllRequested;

    public ShellSidebar(NavigationView view, Workstation station)
    {
        this.view = view;
        this.station = station;
        avatars = new SidebarAvatars(station.Art);
        view.ItemInvoked += (_, args) => Run(args.InvokedItemContainer as NavigationViewItem);
    }

    HostView Shell => station.Shell;

    /// <summary>One choice per turn. Moving the selection while a choice is handled makes WinUI
    /// report the newly selected row too, and a row that cannot be selected a second time (a screen
    /// reader selects rows instead of clicking them). Two dialogs at once would close the app.</summary>
    void Run(NavigationViewItem? item)
    {
        if (handling || item is not { IsEnabled: true, Tag: Action action }) return;
        handling = true;
        view.DispatcherQueue.TryEnqueue(() => handling = false);
        action();
    }

    public string? FirstMember => members.Keys.FirstOrDefault();
    public string TitleOf(SidebarTarget target) => target switch
    {
        SidebarTarget.Route route => routes.TryGetValue(route.Tag, out var row) ? row.Title : "",
        SidebarTarget.Member member => members.TryGetValue(member.Id, out var row) ? row.Shown?.Look.Name ?? "" : "",
        SidebarTarget.Project => routes["projects"].Title,
        _ => "",
    };

    /// <summary>Everything quick navigation can jump to.</summary>
    public IEnumerable<(string Label, SidebarTarget Target)> Choices =>
        routes.Select(route => (route.Value.Title, (SidebarTarget)new SidebarTarget.Route(route.Key)))
            .Concat(members.Select(member => (member.Value.Shown?.Look.Name ?? member.Key, (SidebarTarget)new SidebarTarget.Member(member.Key))))
            .Concat(projects.Select(project => (project.Value.Title, (SidebarTarget)new SidebarTarget.Project(project.Key))));

    /// <summary>Brings the rows in line with the host. Rows are only made again when which ones there are changed.</summary>
    public bool Update(string? repairNotice)
    {
        avatars.BeginUpdate(Shell.Value<bool>("isLoaded"), repairNotice);
        var current = Shell.Entries<ShellMember>("members");
        var listed = Shell.Entries<ShellProject>("projects");
        var plan = $"{T.English}|{string.Join(',', current.Select(member => member.Look.Id))}|{string.Join(',', listed.Select(project => $"{project.Id}{project.Title}"))}";
        var choicesChanged = plan != built;
        if (choicesChanged)
        {
            built = plan;
            Rebuild(current, listed);
        }
        foreach (var member in current)
        {
            var row = members[member.Look.Id];
            choicesChanged |= row.Shown?.Look.Name != member.Look.Name;
            Show(member, row);
        }
        foreach (var project in listed) Mark(projects[project.Id].Item, project);
        Count("attention", Shell.Value<int>("attention"));
        Count("command-rooms", Shell.Value<int>("approvals"));
        ShowLive(Shell.Value<bool>("isLive"));
        if (newProject is not null) newProject.IsEnabled = Shell.Value<string>("storage") == "saved";
        return choicesChanged;
    }

    void Rebuild(IReadOnlyList<ShellMember> current, IReadOnlyList<ShellProject> listed)
    {
        routes.Clear();
        members.Clear();
        projects.Clear();
        view.MenuItems.Clear();
        view.FooterMenuItems.Clear();

        var top = view.MenuItems;
        AddRoute(top, "home", T.Of("首頁", "Home"), "\uE80F");
        AddRoute(top, "attention", T.Of("待你處理", "Needs Attention"), "\uE9D5");
        AddHeader(T.Of("團隊", "Team"));
        foreach (var member in current) AddMember(member);
        AddRoute(top, "members", T.Of("管理人物卡", "Manage Members"), "\uE8D4");
        AddHeader(T.Of("一起工作", "Together"));
        AddRoute(top, "lounge", T.Of("茶歇室", "Lounge"), "\uEC32");
        AddRoute(top, "roundtable", T.Of("圓桌", "Roundtable"), "\uE8F2");
        AddRoute(top, "command-rooms", T.Of("指揮室", "Command Rooms"), "\uE7C1");
        AddRoute(top, "live", T.Of("直播間", "Live Room"), "\uE714");
        AddRoute(top, "schedules", T.Of("排程與自動對話", "Schedules & Auto Chat"), "\uE787");
        AddHeader(T.Of("專案", "Projects"));
        AddRoute(top, "projects", T.Of("專案工作區", "Project Workspace"), "\uE8B7");
        foreach (var project in listed) AddProject(project);
        newProject = Command(T.Of("新增專案", "New Project"), "\uE710", () => NewProjectRequested?.Invoke());
        top.Add(newProject);

        var bottom = view.FooterMenuItems;
        AddRoute(bottom, "quotas", T.Of("用量與額度", "Usage & Quotas"), "\uE9D9");
        bottom.Add(Command(T.Of("全部中止", "Stop Everything"), "\uEE95", () => StopAllRequested?.Invoke()));
        AddRoute(bottom, "settings", T.Of("設定與連接", "Settings & Connections"), "\uE713");
        Select(selection);
    }

    public void Select(SidebarTarget? target)
    {
        selection = target;
        view.SelectedItem = target switch
        {
            SidebarTarget.Route route => routes.TryGetValue(route.Tag, out var row) ? row.Item : null,
            SidebarTarget.Member member => members.TryGetValue(member.Id, out var row) ? row.Item : null,
            SidebarTarget.Project project => projects.TryGetValue(project.Id, out var row) ? row.Item : routes["projects"].Item,
            _ => null,
        };
    }

    void Count(string route, int count)
    {
        var (item, title) = routes[route];
        if ((item.InfoBadge?.Value ?? 0) == count) return;
        item.InfoBadge = count == 0 ? null : new InfoBadge { Value = count, Style = (Style)Application.Current.Resources["StudioCountBadge"] };
        AutomationProperties.SetName(item, count == 0 ? title : T.Of($"{title}，{count} 件", $"{title}, {count}"));
    }

    void ShowLive(bool isLive)
    {
        var (item, title) = routes["live"];
        var name = isLive ? T.Of($"{title}，直播中", $"{title}, on air") : title;
        if (AutomationProperties.GetName(item) == name) return;
        AutomationProperties.SetName(item, name);
        item.Content = !isLive ? title : new Grid
        {
            Children =
            {
                new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center },
                new StudioBadge { Text = "LIVE", Tone = StudioTone.Orange, HorizontalAlignment = HorizontalAlignment.Right },
            },
        };
    }

    /// <summary>A project that waits for the owner gets a dot.</summary>
    static void Mark(NavigationViewItem item, ShellProject project)
    {
        if (item.InfoBadge is not null == project.NeedsYou) return;
        item.InfoBadge = project.NeedsYou ? new InfoBadge() : null;
        AutomationProperties.SetName(item, project.NeedsYou ? T.Of($"{project.Title}，待你處理", $"{project.Title}, needs you") : project.Title);
    }

    void Show(ShellMember member, MemberRow row)
    {
        if (avatars.NeedsUpdate(member, row.Shown)) row.Avatar.Set(station.Art, member.Look, 28, member.IsBusy);
        if (member == row.Shown) return;
        if (row.Name.Text != member.Look.Name) row.Name.Text = member.Look.Name;
        row.Shown = member;
        var status = member.IsBusy ? T.Of("正在工作", "Working") : member.Status.Length > 0 ? member.Status : T.Of("空閒中", "Available");
        row.Status.Text = member.Quota is { } left ? $"{status} · {T.Of($"剩 {left:0}%", $"{left:0}% left")}" : status;
        var detail = member.Quota is { } percent
            ? T.Of($"{member.Look.Name}，{status}，{member.QuotaWindow}額度剩餘 {percent:0}%", $"{member.Look.Name}, {status}, {percent:0}% of {member.QuotaWindow} left")
            : $"{member.Look.Name}，{status}";
        AutomationProperties.SetName(row.Item, detail);
        ToolTipService.SetToolTip(row.Item, detail);
    }

    void AddHeader(string title) => view.MenuItems.Add(new NavigationViewItemHeader { Content = title });

    void AddRoute(IList<object> list, string tag, string title, string glyph)
    {
        var item = Row(title, glyph, () => Chosen?.Invoke(new SidebarTarget.Route(tag)));
        routes.Add(tag, (item, title));
        list.Add(item);
    }

    void AddProject(ShellProject project)
    {
        var item = Row(project.Title, "\uE8A5", () => Chosen?.Invoke(new SidebarTarget.Project(project.Id)));
        projects.Add(project.Id, (item, project.Title));
        view.MenuItems.Add(item);
    }

    void AddMember(ShellMember member)
    {
        var id = member.Look.Id;
        var name = new TextBlock { TextTrimming = TextTrimming.CharacterEllipsis };
        var status = new TextBlock
        {
            Style = (Style)Application.Current.Resources["StudioCaption"], TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis,
        };
        var labels = new StackPanel
        {
            VerticalAlignment = VerticalAlignment.Center,
            Children = { name, status },
        };
        Grid.SetColumn(labels, 1);
        var avatar = new StudioAvatar { VerticalAlignment = VerticalAlignment.Center };
        // Without an icon the row's content starts at the edge, so the closed pane still shows the
        // face. The margin centers it under the icons and lines the name up with the other rows.
        var content = new Grid
        {
            ColumnSpacing = 10, Margin = new Thickness(-2, 4, 0, 4),
            ColumnDefinitions = { new ColumnDefinition { Width = GridLength.Auto }, new ColumnDefinition() },
            Children = { avatar, labels },
        };
        var profile = new MenuFlyoutItem { Text = T.Of("人物卡", "Member Card"), Icon = new FontIcon { Glyph = "\uE8D4" } };
        profile.Click += (_, _) => ProfileRequested?.Invoke(id);
        var item = new NavigationViewItem
        {
            Content = content, Tag = (Action)(() => Chosen?.Invoke(new SidebarTarget.Member(id))), ContextFlyout = new MenuFlyout { Items = { profile } },
        };
        // WinUI moves the content 4 px when the pane closes; the face would leave the icon column.
        item.Resources["NavigationViewItemContentPresenterMargin"] = new Thickness(0, -1, 8, -1);
        members.Add(id, new MemberRow(item, avatar, name, status));
        view.MenuItems.Add(item);
    }

    static NavigationViewItem Command(string title, string glyph, Action run)
    {
        var item = Row(title, glyph, run);
        item.SelectsOnInvoked = false;
        return item;
    }

    static NavigationViewItem Row(string title, string glyph, Action run)
    {
        var item = new NavigationViewItem { Content = title, Icon = new FontIcon { Glyph = glyph }, Tag = run };
        AutomationProperties.SetName(item, title);
        return item;
    }
}
