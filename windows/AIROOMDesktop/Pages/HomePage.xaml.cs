using System.ComponentModel;
using System.Diagnostics;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages;

/// <summary>The first page: the greeting, who is in the studio, the check before work and the projects.</summary>
public sealed partial class HomePage : HostPage
{
    sealed record Project(Guid Id, string Title, string Folder, string Status, string Tone, bool CanOpen);

    readonly Dictionary<string, (HomeCard Value, HomeMemberCard Card)> cards = [];
    readonly Dictionary<string, (HomeCheck Value, HomePreflightRow Row)> checks = [];
    /// <summary>The greeting and the picture follow the time of day.</summary>
    readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMinutes(5) };

    public HomePage()
    {
        InitializeComponent();
        timer.Tick += (_, _) => ShowTime();
    }

    protected override string ViewName => "home";

    protected override void Opened()
    {
        Welcome.Text = T.Of("歡迎來到 AIROOM。", "Welcome to AIROOM.");
        Pitch.Text = T.Of("讓你的 AI 成員一起討論、獨立比較提案，或在你確認後將修改寫入專案。",
            "Talk with your AI teammates, compare independent ideas, and approve project changes before writeback.");
        ProjectsText.Text = T.Of("打開專案工作區", "Open Projects");
        LoungeText.Text = T.Of("前往茶歇室", "Visit Lounge");
        MembersText.Text = T.Of("管理人物卡", "Manage Members");
        AutomationProperties.SetName(ProjectsButton, ProjectsText.Text);
        AutomationProperties.SetName(LoungeButton, LoungeText.Text);
        AutomationProperties.SetName(MembersButton, MembersText.Text);
        MemberLabel.Text = T.Of("位成員", "members");
        WorkingLabel.Text = T.Of("正在工作", "working");
        AttentionLabel.Text = T.Of("待你處理", "need you");
        PreflightHeader.Title = T.Of("開工前檢查", "Preflight Checklist");
        SignInNotice.Text = T.Of("「去登入」會開一個命令視窗，執行官方程式自己的登入流程；AIROOM 不接觸帳號密碼或 Token。",
            "\"Sign in\" opens a command window with the official CLI's own login; AIROOM never handles passwords or tokens.");
        ProjectHeader.Title = T.Of("專案進度", "Project Activity");
        NoProjects.Text = T.Of("還沒有專案。可以先新增一個資料夾。", "No projects yet. Add a project folder to begin.");
        AllProjectsButton.Content = T.Of("查看專案", "View Projects");
        Footnote.Text = T.Of("所有工作台紀錄保存在本機。外部 AI CLI 可能需要連接其官方服務。",
            "Workbench history stays on this device. External AI CLIs may connect to their official services.");
        ShowTime();
        timer.Start();
    }

    protected override void Left() => timer.Stop();

    protected override void Show(Changes changes)
    {
        var projects = View.Value<int>("projectCount");
        MemberCount.Text = View.Value<int>("memberCount").ToString();
        WorkingCount.Text = View.Value<int>("workingCount").ToString();
        AttentionCount.Text = View.Value<int>("attentionCount").ToString();
        ProjectCount.Text = projects.ToString();
        ProjectLabel.Text = T.Of("個專案", projects == 1 ? "project" : "projects");
        if (changes.Any("ownerName")) ShowTime();
        if (changes.Any("cards")) ShowCards();
        if (changes.Any("checks")) ShowChecks();
        if (changes.Any("projects")) ShowProjects();
    }

    void ShowTime()
    {
        var hour = DateTime.Now.Hour;
        var word = hour switch
        {
            >= 5 and < 11 => T.Of("早安", "Good morning"),
            >= 11 and < 17 => T.Of("午安", "Good afternoon"),
            >= 17 and < 22 => T.Of("晚上好", "Good evening"),
            _ => T.Of("夜深了", "Late night"),
        };
        var name = View.IsCurrent ? View.Value<string>("ownerName") : null;
        Greeting.Text = string.IsNullOrEmpty(name) ? word : word + T.Of("，", ", ") + name;
        // The picture's evening ends an hour before the greeting's, as on the Mac.
        Backdrop.Show(hour switch { >= 5 and < 11 => "morning.webp", >= 11 and < 17 => "afternoon.webp", >= 17 and < 21 => "evening.webp", _ => "night.webp" });
    }

    void ShowCards()
    {
        var values = View.Entries<HomeCard>("cards");
        foreach (var id in cards.Keys.Except(values.Select(value => value.Look.Id)).ToArray())
        {
            Cards.Children.Remove(cards[id].Card);
            cards.Remove(id);
        }
        for (var index = 0; index < values.Count; index++)
        {
            var value = values[index];
            var id = value.Look.Id;
            if (!cards.TryGetValue(id, out var shown))
            {
                var card = new HomeMemberCard();
                card.ProfileRequested += member => Go(new SidebarTarget.Route("members", member));
                card.DeskRequested += member => Go(new SidebarTarget.Member(member));
                shown = (null!, card);
            }
            if (!ReferenceEquals(shown.Value, value)) shown.Card.Set(Station.Art, value);
            cards[id] = (value, shown.Card);
            Place(Cards, shown.Card, index);
        }
    }

    void ShowChecks()
    {
        var values = View.Entries<HomeCheck>("checks");
        foreach (var id in checks.Keys.Except(values.Select(value => value.Look.Id)).ToArray())
        {
            Checks.Children.Remove(checks[id].Row);
            checks.Remove(id);
        }
        for (var index = 0; index < values.Count; index++)
        {
            var value = values[index];
            var id = value.Look.Id;
            if (!checks.TryGetValue(id, out var shown))
            {
                var row = new HomePreflightRow();
                row.SignInRequested += program => _ = SignIn(program);
                row.CheckRequested += program => _ = Station.Do("home.check", new { program });
                row.SettingsRequested += () => Go(new SidebarTarget.Route("settings"));
                shown = (null!, row);
            }
            if (!ReferenceEquals(shown.Value, value)) shown.Row.Set(Station.Art, value);
            checks[id] = (value, shown.Row);
            Place(Checks, shown.Row, index);
        }
    }

    /// <summary>Moves a child only when it is not where it belongs, so it keeps the keyboard.</summary>
    static void Place(Panel panel, UIElement child, int index)
    {
        var now = panel.Children.IndexOf(child);
        if (now == index) return;
        if (now >= 0) panel.Children.RemoveAt(now);
        panel.Children.Insert(index, child);
    }

    async Task SignIn(string program)
    {
        if (await Station.Ask<string>("home.signIn", new { program }) is not { } script) return;
        // A command file opens in a window of its own, where the owner signs in.
        try { Process.Start(new ProcessStartInfo(script) { UseShellExecute = true }); }
        catch (Win32Exception error) { Station.Refuse(T.Of($"登入視窗打不開：{error.Message}", $"The sign-in window did not open: {error.Message}")); }
    }

    void ShowProjects()
    {
        var projects = View.Entries<Project>("projects");
        NoProjects.Visibility = When(projects.Count == 0);
        ProjectRows.Visibility = When(projects.Count > 0);
        ProjectRows.Children.Clear();
        foreach (var project in projects) ProjectRows.Children.Add(Row(project));
    }

    FrameworkElement Row(Project project)
    {
        var words = new StackPanel { Spacing = 2 };
        words.Children.Add(new TextBlock { Text = project.Title, Style = Named("StudioBodyStrong"), MaxLines = 2, TextTrimming = TextTrimming.CharacterEllipsis });
        words.Children.Add(new TextBlock { Text = project.Folder, Style = Named("StudioCaption"), TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis });
        var badge = new StudioBadge
        {
            Text = project.Status, VerticalAlignment = VerticalAlignment.Center,
            Tone = Enum.TryParse<StudioTone>(project.Tone, ignoreCase: true, out var tone) ? tone : StudioTone.Neutral,
        };
        var line = new Grid { ColumnSpacing = 8 };
        line.ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star) });
        line.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
        Grid.SetColumn(badge, 1);
        line.Children.Add(words);
        line.Children.Add(badge);
        ToolTipService.SetToolTip(line, $"{project.Title}\n{project.Folder}");
        // The rows reach past the panel's text edge by their own padding, so both kinds line up.
        if (!project.CanOpen) return new Border { Child = line, Padding = new Thickness(0, 4, 0, 4) };
        var button = new Button
        {
            Content = line, Style = Named("StudioQuietButton"), Padding = new Thickness(8, 6, 8, 6), Margin = new Thickness(-9, 0, -9, 0),
            HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Stretch,
        };
        AutomationProperties.SetName(button, $"{project.Title}，{project.Status}，{project.Folder}");
        button.Click += (_, _) => Go(new SidebarTarget.Project(project.Id));
        return button;
    }

    static Style Named(string key) => (Style)Application.Current.Resources[key];

    /// <summary>The two panels stand side by side, or one under the other in a narrow window.</summary>
    void OnPanelsSized(object sender, SizeChangedEventArgs args)
    {
        var narrow = args.NewSize.Width < 700;
        SecondColumn.Width = narrow ? new GridLength(0) : new GridLength(1, GridUnitType.Star);
        // The gap between the two goes where they meet.
        (Panels.ColumnSpacing, Panels.RowSpacing) = narrow ? (0.0, 16.0) : (16.0, 0.0);
        Grid.SetColumn(ProjectPanel, narrow ? 0 : 1);
        Grid.SetRow(ProjectPanel, narrow ? 1 : 0);
    }

    void Go(SidebarTarget target) => MainWindow.Of(this)?.Open(target);
    void OnProjects(object sender, RoutedEventArgs args) => Go(new SidebarTarget.Route("projects"));
    void OnLounge(object sender, RoutedEventArgs args) => Go(new SidebarTarget.Route("lounge"));
    void OnMembers(object sender, RoutedEventArgs args) => Go(new SidebarTarget.Route("members"));
}
