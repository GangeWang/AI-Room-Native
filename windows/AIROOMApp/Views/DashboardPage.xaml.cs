using System.ComponentModel;
using AIROOMApp.Controls;
using AIROOMApp.ViewModels;
using AIROOMCore;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Microsoft.UI.Xaml.Media.Imaging;
using System.Runtime.InteropServices.WindowsRuntime;

namespace AIROOMApp.Views;

/// <summary>首頁: the welcome dashboard — member cards, a preflight checklist and
/// project activity. Ported from the macOS StudioDashboard.</summary>
public sealed partial class DashboardPage : Page
{
    public DashboardPage()
    {
        InitializeComponent();
        Root.SizeChanged += OnPageSizeChanged;
        Render();
        App.Model.PropertyChanged += OnModelPropertyChanged;
    }

    WorkbenchModel Model => App.Model;

    void OnPageSizeChanged(object sender, SizeChangedEventArgs args)
    {
        if (Math.Abs(args.PreviousSize.Width - args.NewSize.Width) < 40) return;
        _ = DispatcherQueue.TryEnqueue(Render);
    }

    void OnModelPropertyChanged(object? sender, PropertyChangedEventArgs args)
    {
        if (args.PropertyName is null
            or nameof(WorkbenchModel.BusyAgents)
            or nameof(WorkbenchModel.FlowVersion)
            or nameof(WorkbenchModel.AutomationVersion)
            or nameof(WorkbenchModel.CallUsageText))
        {
            _ = DispatcherQueue.TryEnqueue(Render);
        }
    }

    void Render()
    {
        Root.Children.Clear();
        RenderWelcome();
        RenderMemberCards();
        RenderPanels();
        Root.Children.Add(new TextBlock
        {
            Text = "所有工作台紀錄保存在本機。外部 AI CLI 可能需要連接其官方服務。",
            FontSize = 11,
            Opacity = 0.7,
        });
    }

    /// <summary>The same time-of-day artwork the lounge lights itself with.</summary>
    static string BackdropFor(DateTime now) => now.Hour switch
    {
        >= 5 and < 11 => "morning.webp",
        >= 11 and < 17 => "afternoon.webp",
        >= 17 and < 22 => "evening.webp",
        _ => "night.webp",
    };

    static string Greeting(DateTime now)
    {
        var name = App.Model.Archive.Settings.UserName.Trim();
        var word = now.Hour switch
        {
            >= 5 and < 11 => "早安",
            >= 11 and < 17 => "午安",
            >= 17 and < 22 => "晚上好",
            _ => "夜深了",
        };
        return name.Length == 0 ? word : word + "，" + name;
    }

    static Windows.UI.Color WithAlpha(Windows.UI.Color color, double alpha)
    {
        var copy = color;
        copy.A = (byte)Math.Round(255 * Math.Clamp(alpha, 0, 1));
        return copy;
    }

    /// <summary>A capsule chip: tinted glyph, the count, the label.</summary>
    static Border StatChip(int value, string label, Windows.UI.Color tint)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        row.Children.Add(new TextBlock
        {
            Text = "\u25C6",
            FontSize = 10,
            Foreground = new SolidColorBrush(tint),
            VerticalAlignment = VerticalAlignment.Center,
        });
        row.Children.Add(new TextBlock
        {
            Text = value.ToString(),
            FontSize = 17,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center,
        });
        row.Children.Add(new TextBlock
        {
            Text = label,
            FontSize = 12,
            Opacity = 0.8,
            VerticalAlignment = VerticalAlignment.Center,
        });
        return new Border
        {
            Child = row,
            CornerRadius = new CornerRadius(14),
            Padding = new Thickness(12, 6, 14, 6),
            Background = (Brush)Application.Current.Resources["StudioElevatedBrush"],
            BorderBrush = (Brush)Application.Current.Resources["StudioBorderBrush"],
            BorderThickness = new Thickness(1),
            HorizontalAlignment = HorizontalAlignment.Left,
        };
    }

    /// <summary>The hero: a banner lit by the time-of-day artwork, the paper
    /// fading in from the left so the copy sits on a calm field. Ported from
    /// the macOS StudioDashboard hero.</summary>
    void RenderWelcome()
    {
        var now = DateTime.Now;
        var surface = (Windows.UI.Color)Application.Current.Resources["StudioSurfaceColor"];
        var ink = (Brush)Application.Current.Resources["StudioInkBrush"];

        var content = new Grid { Clip = null };
        content.Children.Add(new Image
        {
            Source = new BitmapImage(new Uri("ms-appx:///Assets/" + BackdropFor(now))),
            Stretch = Stretch.UniformToFill,
            Opacity = 0.62,
        });
        var fade = new LinearGradientBrush
        {
            StartPoint = new Windows.Foundation.Point(0, 0),
            EndPoint = new Windows.Foundation.Point(1, 0),
        };
        fade.GradientStops.Add(new GradientStop { Color = surface, Offset = 0 });
        fade.GradientStops.Add(new GradientStop { Color = WithAlpha(surface, 0.92), Offset = 0.42 });
        fade.GradientStops.Add(new GradientStop { Color = WithAlpha(surface, 0.35), Offset = 0.78 });
        fade.GradientStops.Add(new GradientStop { Color = WithAlpha(surface, 0.15), Offset = 1 });
        content.Children.Add(new Microsoft.UI.Xaml.Shapes.Rectangle { Fill = fade });

        var copy = new StackPanel { Spacing = 12, Padding = new Thickness(26, 22, 26, 20) };
        copy.Children.Add(new TextBlock
        {
            Text = Greeting(now),
            FontSize = 15,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Opacity = 0.8,
        });
        copy.Children.Add(new TextBlock
        {
            Text = "歡迎來到 AIROOM。",
            FontSize = 32,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Foreground = ink,
        });
        copy.Children.Add(new TextBlock
        {
            Text = "讓你的 AI 成員一起討論、獨立比較提案，或在你確認後將修改寫入專案。",
            FontSize = 15,
            Opacity = 0.85,
            TextWrapping = TextWrapping.Wrap,
            MaxWidth = 560,
            HorizontalAlignment = HorizontalAlignment.Left,
        });
        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Margin = new Thickness(0, 2, 0, 0) };
        actions.Children.Add(NavButton("打開專案工作區", "projects", accent: true));
        actions.Children.Add(NavButton("前往茶歇室", "lounge"));
        actions.Children.Add(NavButton("管理人物卡", "members"));
        copy.Children.Add(actions);
        var chips = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Margin = new Thickness(0, 6, 0, 0) };
        chips.Children.Add(StatChip(Model.Archive.Members.Count(member => !member.CardHidden), "位成員",
            (Windows.UI.Color)Application.Current.Resources["StudioPlumColor"]));
        chips.Children.Add(StatChip(Model.BusyAgents.Count, "正在工作",
            (Windows.UI.Color)Application.Current.Resources["StudioOrangeColor"]));
        chips.Children.Add(StatChip(Model.AttentionCount, "待你處理",
            (Windows.UI.Color)Application.Current.Resources["StudioRoseColor"]));
        chips.Children.Add(StatChip(Model.Archive.ProjectFlows?.Count ?? 0, "個專案",
            (Windows.UI.Color)Application.Current.Resources["StudioSkyColor"]));
        copy.Children.Add(chips);
        content.Children.Add(copy);

        Root.Children.Add(new Border
        {
            Child = content,
            CornerRadius = new CornerRadius(22),
            BorderBrush = (Brush)Application.Current.Resources["StudioBorderBrush"],
            BorderThickness = new Thickness(1),
            Height = 300,
            HorizontalAlignment = HorizontalAlignment.Stretch,
        });
    }

    Button NavButton(string label, string tag, bool accent = false)
    {
        var button = new Button { Content = label };
        if (accent) button.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        button.Click += (_, _) => App.Window.NavigateTo(tag);
        return button;
    }

    /// <summary>The member cards: artwork on top, the name row with the
    /// executor mark, status and motto, then the two actions. Under the
    /// pointer the card gains its member's color outline. Ported from the
    /// macOS member grid (without the Vision subject lift, which is a
    /// macOS-only API).</summary>
    double cardLayoutWidth;

    void RenderMemberCards()
    {
        // Fit the row to the real width so both windowed and maximized reads
        // are balanced: no ragged gap on the right, one full row of cards.
        var usable = Math.Max(480, (Root.ActualWidth > 0 ? Root.ActualWidth : cardLayoutWidth) - 4);
        var perRow = Math.Max(2, Math.Min(6, (int)Math.Floor(usable / 258)));
        var itemWidth = Math.Floor((usable - 14 * (perRow - 1)) / perRow);
        cardLayoutWidth = usable;
        var wrap = new VariableSizedWrapGrid
        {
            Orientation = Orientation.Horizontal,
            ItemWidth = (int)itemWidth,
            ItemHeight = 452,
        };
        foreach (var agent in Model.Archive.Members.Where(member => !member.CardHidden).Select(member => member.Agent))
        {
            var card = Model.Card(agent);
            var busy = Model.BusyAgents.Contains(agent);
            var tint = Model.StudioTint(agent, card);
            var tintBrush = new SolidColorBrush(tint);
            var executor = Model.ExecutorOf(agent);

            // Artwork on top: the member's own picture, else their initial on
            // their tint. (The macOS cut-out relief uses Vision; not portable.)
            Microsoft.UI.Xaml.FrameworkElement top;
            var (art, _) = Model.AvatarOrPortrait(card);
            if (art is { Length: > 0 })
            {
                var image = new Image { Stretch = Stretch.UniformToFill };
                _ = new BitmapImage(new Uri("ms-appx:///Assets/claudia.webp"));
                var stream = new MemoryStream(art).AsRandomAccessStream();
                var bitmap = new BitmapImage();
                _ = bitmap.SetSourceAsync(stream);
                image.Source = bitmap;
                top = new Grid
                {
                    Background = new SolidColorBrush(Microsoft.UI.ColorHelper.FromArgb(255, 0xF0, 0xEC, 0xE5)),
                    Children = { image },
                };
            }
            else
            {
                top = new Grid
                {
                    Background = new SolidColorBrush(Microsoft.UI.ColorHelper.FromArgb(255, 0xF0, 0xEC, 0xE5)),
                    Children =
                    {
                        new TextBlock
                        {
                            Text = (card?.Name ?? agent.RawValue).First().ToString().ToUpperInvariant(),
                            FontSize = 64,
                            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                            Foreground = tintBrush,
                            HorizontalAlignment = HorizontalAlignment.Center,
                            VerticalAlignment = VerticalAlignment.Center,
                        },
                    },
                };
            }

            var info = new Grid { Margin = new Thickness(14, 12, 14, 14), VerticalAlignment = VerticalAlignment.Stretch };
            info.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            info.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            info.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            info.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            info.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            int infoRow = 0;
            void InfoAdd(Microsoft.UI.Xaml.FrameworkElement element)
            {
                Grid.SetRow(element, infoRow++);
                info.Children.Add(element);
            }
            var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            head.Children.Add(new Ellipse
            {
                Width = 8,
                Height = 8,
                Fill = new SolidColorBrush(busy
                    ? (Windows.UI.Color)Application.Current.Resources["StudioOrangeColor"]
                    : (Windows.UI.Color)Application.Current.Resources["StudioMossColor"]),
                VerticalAlignment = VerticalAlignment.Center,
            });
            head.Children.Add(new TextBlock
            {
                Text = card?.Name ?? agent.RawValue,
                FontSize = 16,
                FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
                VerticalAlignment = VerticalAlignment.Center,
            });
            head.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(9),
                Padding = new Thickness(7, 2, 8, 2),
                Background = (Brush)Application.Current.Resources["StudioElevatedBrush"],
                Child = new TextBlock
                {
                    Text = executor.ShortName(),
                    FontSize = 11,
                    Opacity = 0.75,
                    VerticalAlignment = VerticalAlignment.Center,
                },
                VerticalAlignment = VerticalAlignment.Center,
            });
            InfoAdd(head);
            InfoAdd(new TextBlock
            {
                Text = busy ? "正在工作"
                    : card?.Enabled == false ? "尚未啟用"
                    : "準備就緒時可以接收訊息",
                FontSize = 12,
                Opacity = 0.75,
            });
            if (card is { } details && details.Motto.Trim().Length > 0)
            {
                InfoAdd(new TextBlock
                {
                    Text = $"「{details.Motto}」",
                    FontSize = 12,
                    FontStyle = Windows.UI.Text.FontStyle.Italic,
                    Opacity = 0.75,
                    MaxLines = 2,
                    TextWrapping = TextWrapping.Wrap,
                });
            }
            var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 2, 0, 0) };
            var profile = new Button { Content = "人物卡", FontSize = 12, Padding = new Thickness(9, 2, 9, 4) };
            profile.Click += (_, _) => App.Window.NavigateTo("members");
            actions.Children.Add(profile);
            var open = new Button
            {
                Content = "前往工位 →",
                FontSize = 12,
                Padding = new Thickness(9, 2, 9, 4),
                Style = (Style)Application.Current.Resources["AccentButtonStyle"],
            };
            open.IsEnabled = card?.Enabled != false;
            open.Click += (_, _) => App.Window.NavigateTo("workstation");
            actions.Children.Add(open);
            Grid.SetRow(actions, info.RowDefinitions.Count - 1);
            info.Children.Add(actions);

            var rows = new Grid();
            rows.RowDefinitions.Add(new RowDefinition { Height = new GridLength(212) });
            rows.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            Grid.SetRow(top, 0);
            rows.Children.Add((FrameworkElement)top);
            Microsoft.UI.Xaml.FrameworkElement divider = new Microsoft.UI.Xaml.Shapes.Rectangle
            {
                Height = 1,
                Fill = (Brush)Application.Current.Resources["StudioHairlineBrush"],
                VerticalAlignment = VerticalAlignment.Top,
            };
            Grid.SetRow(divider, 1);
            rows.Children.Add(divider);
            Grid.SetRow(info, 1);
            rows.Children.Add(info);

            var face = new Border
            {
                Child = rows,
                CornerRadius = new CornerRadius(16),
                BorderBrush = (Brush)Application.Current.Resources["StudioHairlineBrush"],
                BorderThickness = new Thickness(1),
                Background = (Brush)Application.Current.Resources["StudioSurfaceBrush"],
            };
            // Under the pointer the card gains its member's color outline.
            face.PointerEntered += (_, _) => face.BorderBrush = tintBrush;
            face.PointerExited += (_, _) => face.BorderBrush = (Brush)Application.Current.Resources["StudioHairlineBrush"];
            wrap.Children.Add(face);
        }
        Root.Children.Add(wrap);
    }

    void RenderPanels()
    {
        var columns = new Grid { ColumnSpacing = 14 };
        columns.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        columns.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var preflight = Panel(PreflightPanel());
        Grid.SetColumn(preflight, 0);
        columns.Children.Add(preflight);
        var projects = Panel(ProjectPanel());
        Grid.SetColumn(projects, 1);
        columns.Children.Add(projects);
        Root.Children.Add(columns);
    }

    UIElement PreflightPanel()
    {
        var panel = new StackPanel { Spacing = 10 };
        panel.Children.Add(new TextBlock { Text = "開工前檢查", FontSize = 15, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        foreach (var agent in Model.MemberIDs)
        {
            var executor = Model.ExecutorOf(agent);
            var status = Model.OfficialCLIStatuses.GetValueOrDefault(executor, OfficialCLIStatus.Checking);
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            row.Children.Add(AvatarFor(agent, 26));
            row.Children.Add(new TextBlock
            {
                Text = Model.MemberName(agent),
                FontSize = 13,
                VerticalAlignment = VerticalAlignment.Center,
            });
            row.Children.Add(new Border { HorizontalAlignment = HorizontalAlignment.Stretch });
            switch (status)
            {
                case OfficialCLIStatus.Authenticated:
                    row.Children.Add(new TextBlock { Text = "✓ 已就緒", FontSize = 12, Foreground = new SolidColorBrush(Microsoft.UI.Colors.Green), VerticalAlignment = VerticalAlignment.Center });
                    break;
                case OfficialCLIStatus.NotLoggedIn:
                    row.Children.Add(new TextBlock { Text = "需要登入", FontSize = 12, Foreground = new SolidColorBrush(Microsoft.UI.Colors.Orange), VerticalAlignment = VerticalAlignment.Center });
                    var login = new Button { Content = "去登入", FontSize = 12, Padding = new Thickness(8, 2, 8, 4) };
                    var loginExecutor = executor;
                    login.Click += (_, _) => Model.OpenOfficialLogin(loginExecutor);
                    row.Children.Add(login);
                    row.Children.Add(Recheck(executor));
                    break;
                case OfficialCLIStatus.MissingExecutable:
                    row.Children.Add(new TextBlock { Text = "缺少程式", FontSize = 12, Foreground = new SolidColorBrush(Microsoft.UI.Colors.Red), VerticalAlignment = VerticalAlignment.Center });
                    row.Children.Add(NavButton("設定路徑", "settings"));
                    break;
                case OfficialCLIStatus.Checking:
                    row.Children.Add(new ProgressRing { Width = 14, Height = 14, IsActive = true, VerticalAlignment = VerticalAlignment.Center });
                    row.Children.Add(new TextBlock { Text = "檢查中", FontSize = 12, Opacity = 0.7, VerticalAlignment = VerticalAlignment.Center });
                    break;
                default:
                    row.Children.Add(new TextBlock { Text = "無法確認", FontSize = 12, Opacity = 0.7, VerticalAlignment = VerticalAlignment.Center });
                    row.Children.Add(Recheck(executor));
                    break;
            }
            panel.Children.Add(row);
        }
        panel.Children.Add(new TextBlock
        {
            Text = "「去登入」會在終端機打開官方程式自己的登入流程；AIROOM 不接觸帳號密碼或 Token。",
            FontSize = 12,
            Opacity = 0.75,
            TextWrapping = TextWrapping.Wrap,
        });
        return Panel(panel);
    }

    Button Recheck(Executor executor)
    {
        var button = new Button { Content = "⟳", FontSize = 12, Padding = new Thickness(6, 2, 6, 4) };
        button.Click += (_, _) => Model.RefreshCLIStatuses();
        return button;
    }

    UIElement ProjectPanel()
    {
        var panel = new StackPanel { Spacing = 10 };
        panel.Children.Add(new TextBlock { Text = "專案進度", FontSize = 15, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        var flows = Model.Flows();
        if (flows.Count == 0)
        {
            panel.Children.Add(new TextBlock { Text = "還沒有專案。可以先新增一個資料夾。", FontSize = 13, Opacity = 0.75 });
        }
        foreach (var flow in flows.Take(4))
        {
            var row = new Grid { ColumnSpacing = 8 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var text = new StackPanel { Spacing = 2 };
            text.Children.Add(new TextBlock { Text = flow.Title, FontSize = 13, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
            text.Children.Add(new TextBlock
            {
                Text = FolderName(flow.Folder),
                FontSize = 11,
                Opacity = 0.7,
                TextTrimming = TextTrimming.CharacterEllipsis,
            });
            Grid.SetColumn(text, 0);
            row.Children.Add(text);
            var pill = new Border
            {
                Padding = new Thickness(8, 1, 8, 3),
                CornerRadius = new CornerRadius(8),
                Background = (Brush)Application.Current.Resources["StudioSurfaceBrush"],
                Child = new TextBlock { Text = flow.Step.Title(), FontSize = 11 },
                VerticalAlignment = VerticalAlignment.Center,
            };
            Grid.SetColumn(pill, 1);
            row.Children.Add(pill);
            panel.Children.Add(row);
        }
        panel.Children.Add(NavButton("查看專案", "projects"));
        return Panel(panel);
    }

    static string FolderName(string folder)
    {
        var name = folder.TrimEnd('\\', '/');
        var index = name.LastIndexOf('\\');
        return index >= 0 ? name[(index + 1)..] : name;
    }

    StudioAvatar AvatarFor(MemberID agent, double size)
    {
        var card = Model.Card(agent);
        var avatar = new StudioAvatar();
        var (art, crop) = Model.AvatarOrPortrait(card);
        avatar.Set(agent, Model.MemberName(agent), card?.Color, size, art, crop, null, null, false);
        return avatar;
    }

    static Border Panel(UIElement content) => new Border
    {
        Child = content,
        Padding = new Thickness(14),
        CornerRadius = new CornerRadius(12),
        Background = (Brush)Application.Current.Resources["StudioSurfaceBrush"],
    };
}
