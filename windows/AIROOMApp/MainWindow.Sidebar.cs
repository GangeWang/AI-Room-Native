using AIROOMApp.Controls;
using AIROOMApp.Views;
using AIROOMCore;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOMApp;

public sealed partial class MainWindow
{
    sealed record SidebarRow(Button Button, Grid Content, TextBlock Label, FontIcon Icon, string Title);
    sealed record MemberRow(Button Button, StudioAvatar Avatar, TextBlock Status, ProgressBar Quota, string Name,
        string? Color, byte[]? Art, PortraitFaceAnchor? Crop);

    readonly Dictionary<string, SidebarRow> routeRows = [];
    readonly Dictionary<MemberID, MemberRow> memberRows = [];
    readonly Dictionary<Guid, SidebarRow> projectRows = [];
    object? sidebarSelection;
    Border? liveBadge;

    void RebuildSidebar()
    {
        SidebarRows.Children.Clear();
        routeRows.Clear();
        memberRows.Clear();
        projectRows.Clear();

        AddRoute("home", "首頁", "\uE80F");
        AddSection("團隊", "\uE8D4", "管理人物卡", () => NavigateTo("members"));
        foreach (var id in App.Model.VisibleAgents)
            AddMember(id);
        if (memberRows.Count == 0)
            AddRoute("workstation", "成員工位", "\uE716");

        AddRoute("lounge", "茶歇室", "\uEC32", top: 16);
        AddRoute("roundtable", "圓桌", "\uE8F2");
        AddRoute("command-rooms", "指揮室", "\uE716");
        AddRoute("attention", "待你處理", "\uE9D5");
        AddRoute("quotas", "用量與額度", "\uE9D9");
        AddRoute("live", "直播間", "\uE823");
        liveBadge = StudioBadge.Create("LIVE", StudioColors.Orange);
        Grid.SetColumn(liveBadge, 2);
        routeRows["live"].Content.Children.Add(liveBadge);
        UpdateLiveBadge();
        AddRoute("automation", "排程與自動對話", "\uE787");
        AddSection("專案", "\uE710", "新增專案", () =>
        {
            NavigateTo("projects");
            if (ContentFrame.Content is ProjectsPage page) page.OpenNewProject();
        });
        AddRoute("projects", "專案工作區", "\uE8B7");
        foreach (var project in App.Model.Flows().Take(8))
        {
            var row = CreateSidebarRow(project.Title, "\uE8A5");
            row.Button.Click += (_, _) => NavigateToProject(project.Id);
            projectRows.Add(project.Id, row);
            SidebarRows.Children.Add(row.Button);
        }
        AddRoute("members", "管理人物卡", "\uE8D4", top: 12);
        AddRoute("settings", "設定與連接", "\uE713");

        if (sidebarSelection is MemberID current && App.Model.Card(current) is { } card)
            TitleText.Text = card.Name;
        UpdateAttentionCount();
        UpdateMemberPresence();
        SelectSidebar(sidebarSelection);
    }

    void AddRoute(string key, string title, string glyph, double top = 0)
    {
        var row = CreateSidebarRow(title, glyph);
        row.Button.Margin = new Thickness(0, top, 0, 0);
        row.Button.Click += (_, _) => NavigateTo(key);
        routeRows.Add(key, row);
        SidebarRows.Children.Add(row.Button);
    }

    SidebarRow CreateSidebarRow(string title, string glyph)
    {
        var icon = new FontIcon { Glyph = glyph, FontSize = 19, Width = 24 };
        var label = new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis };
        var content = new Grid { ColumnSpacing = 6 };
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        content.ColumnDefinitions.Add(new ColumnDefinition());
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(label, 1);
        content.Children.Add(icon);
        content.Children.Add(label);
        var button = CreateSidebarButton(content, title);
        return new SidebarRow(button, content, label, icon, title);
    }

    void AddSection(string label, string glyph, string actionLabel, Action action)
    {
        var title = new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center, FontSize = 11,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, Opacity = 0.56 };
        AutomationProperties.SetHeadingLevel(title, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level2);
        var row = new Grid { Margin = new Thickness(4, 12, 0, 1), MinHeight = 22 };
        var actionButton = SidebarAccessory(glyph, actionLabel, action);
        actionButton.HorizontalAlignment = HorizontalAlignment.Right;
        row.Children.Add(title);
        row.Children.Add(actionButton);
        SidebarRows.Children.Add(row);
    }

    static Button SidebarAccessory(string glyph, string label, Action action)
    {
        var button = new Button
        {
            Style = (Style)Application.Current.Resources["StudioSidebarButton"],
            Width = 28, Height = 26, MinHeight = 0, Padding = new Thickness(0),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), Opacity = 0.68,
            HorizontalContentAlignment = HorizontalAlignment.Center,
            Content = new FontIcon { Glyph = glyph, FontSize = 14 },
        };
        button.Click += (_, _) => action();
        AutomationProperties.SetName(button, label);
        ToolTipService.SetToolTip(button, label);
        return button;
    }

    static Button CreateSidebarButton(FrameworkElement contents, string label)
    {
        var button = new Button
        {
            Style = (Style)Application.Current.Resources["StudioSidebarButton"],
            Content = contents,
        };
        ToolTipService.SetToolTip(button, label);
        AutomationProperties.SetName(button, label);
        return button;
    }

    void AddMember(MemberID id)
    {
        var card = App.Model.Card(id);
        var name = App.Model.MemberName(id);
        var avatar = new StudioAvatar { VerticalAlignment = VerticalAlignment.Center };
        var status = new TextBlock { FontSize = 11, Opacity = 0.63, TextTrimming = TextTrimming.CharacterEllipsis };
        var labels = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Children =
            { new TextBlock { Text = name, TextTrimming = TextTrimming.CharacterEllipsis }, status } };
        var content = new Grid { ColumnSpacing = 8, Margin = new Thickness(0, 0, 27, 0) };
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        content.ColumnDefinitions.Add(new ColumnDefinition());
        content.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(labels, 1);
        content.Children.Add(avatar);
        content.Children.Add(labels);
        var quota = new ProgressBar { Width = 17, Height = 3, VerticalAlignment = VerticalAlignment.Center,
            Visibility = Visibility.Collapsed };
        Grid.SetColumn(quota, 2);
        content.Children.Add(quota);
        var button = CreateSidebarButton(content, name);
        button.Height = 38;
        button.Click += (_, _) => NavigateToMember(id);
        var profile = SidebarAccessory("\uE8D4", $"{name} 的人物卡", () => NavigateToProfile(id));
        profile.HorizontalAlignment = HorizontalAlignment.Right;
        profile.VerticalAlignment = VerticalAlignment.Center;
        profile.Margin = new Thickness(0, 0, 6, 0);
        SidebarRows.Children.Add(new Grid { Children = { button, profile } });
        var (art, crop) = App.Model.AvatarOrPortrait(card);
        memberRows.Add(id, new MemberRow(button, avatar, status, quota, name, card?.Color, art, crop));
    }

    void UpdateMemberPresence()
    {
        foreach (var (id, entry) in memberRows)
        {
            var busy = App.Model.BusyAgents.Contains(id);
            var card = App.Model.Card(id);
            var period = RoutinePeriodExtensions.At(DateTimeOffset.Now).ToString().ToLowerInvariant();
            var routine = card?.Routine.GetValueOrDefault(period)?.Trim();
            var status = busy ? "正在工作" : card?.Enabled == false ? "已停用" :
                string.IsNullOrWhiteSpace(routine) ? "空閒中" : routine;
            if (entry.Status.Text != status)
            {
                entry.Status.Text = status;
                entry.Avatar.Set(id, entry.Name, entry.Color, 28, entry.Art, entry.Crop, null, null, busy);
            }
            var quota = App.Model.QuotaOf(id);
            var window = quota is { Status: QuotaStatus.Ready } && quota.IsFresh()
                ? quota.Windows.MinBy(item => item.RemainingPercent) : null;
            entry.Quota.Visibility = window is null ? Visibility.Collapsed : Visibility.Visible;
            if (window is not null) entry.Quota.Value = window.RemainingPercent;
            var detail = window is null ? $"{entry.Name}，{status}" : $"{entry.Name}，{status}，{window.Label}額度剩餘 {window.RemainingPercent:0}%";
            AutomationProperties.SetName(entry.Button, detail);
            ToolTipService.SetToolTip(entry.Button, detail);
        }
    }

    void UpdateLiveBadge()
    {
        if (liveBadge is null || !routeRows.TryGetValue("live", out var row)) return;
        liveBadge.Visibility = App.Model.LiveActive ? Visibility.Visible : Visibility.Collapsed;
        AutomationProperties.SetName(row.Button, App.Model.LiveActive ? "直播間，直播中" : row.Title);
    }

    void UpdateAttentionCount()
    {
        if (!routeRows.TryGetValue("attention", out var row)) return;
        row.Label.Text = App.Model.AttentionCount > 0 ? $"待你處理（{App.Model.AttentionCount}）" : row.Title;
        AutomationProperties.SetName(row.Button, row.Label.Text);
    }

    void UpdateSidebarProjects()
    {
        var projects = App.Model.Flows().Take(8).ToArray();
        if (projects.Length != projectRows.Count
            || !projects.Select(item => (item.Id, item.Title))
                        .SequenceEqual(projectRows.Select(item => (item.Key, item.Value.Title))))
            RebuildSidebar();
    }

    void NavigateToProject(Guid id)
    {
        App.Model.SelectedFlowID = id;
        SelectSidebar(id);
        if (ContentFrame.Content is not ProjectsPage) OpenRoute("projects", "專案工作區");
    }

    void SelectSidebar(object? selection)
    {
        sidebarSelection = selection;
        var resources = Application.Current.Resources;
        var ink = (Brush)resources["StudioInkBrush"];
        var blue = (Brush)resources["StudioNavigationIconBrush"];
        var white = (Brush)resources["StudioNavigationSelectedTextBrush"];
        var fill = (Brush)resources["StudioNavigationSelectedBrush"];
        var transparent = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        void Set(Button button, FontIcon? icon, bool active)
        {
            button.Background = active ? fill : transparent;
            button.Foreground = active ? white : ink;
            if (icon is not null) icon.Foreground = active ? white : blue;
        }
        foreach (var (key, row) in routeRows)
            Set(row.Button, row.Icon, Equals(selection, key));
        foreach (var (id, row) in memberRows)
            Set(row.Button, null, Equals(selection, id));
        foreach (var (id, row) in projectRows)
            Set(row.Button, row.Icon, Equals(selection, id));
    }
}
