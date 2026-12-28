using AIROOM.Client;
using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>A new member: pick a look, a program and a name.</summary>
internal sealed partial class AddMemberForm : UserControl
{
    readonly Dictionary<Button, TemplateItem?> looks = [];
    TemplateItem? chosen;
    Border? blankFace;

    /// <summary>The name says something, so there is a member to add.</summary>
    public event Action<bool>? ReadyChanged;

    public AddMemberForm(ArtStore art, MemberFacts facts)
    {
        InitializeComponent();
        IntroText.Text = T.Of("先選一個形象（之後都能改），再選 TA 用哪個程式。", "Pick a look (all editable later), then the program they run on.");
        NameLabel.Text = T.Of("名字", "Name");
        ProgramLabel.Text = T.Of("使用的程式", "Runs on");
        ProgramBox.ItemsSource = facts.Programs;
        foreach (var template in facts.Templates) AddLook(art, template);
        AddLook(art, null);
        Choose(facts.Templates.FirstOrDefault(template => template.Id == "deepseek"));
        Loaded += (_, _) => Mark();
        ActualThemeChanged += (_, _) => Mark();
    }

    /// <summary>The new member's id. Null when the owner changed their mind.</summary>
    public static async Task<string?> Show(XamlRoot root, Workstation station, MemberFacts facts)
    {
        var form = new AddMemberForm(station.Art, facts);
        string? added = null;
        var dialog = new ContentDialog
        {
            Title = T.Of("新增成員", "Add member"), Content = form, DefaultButton = ContentDialogButton.Primary,
            PrimaryButtonText = T.Of("新增", "Add"), CloseButtonText = T.Of("取消", "Cancel"),
        };
        dialog.Resources["ContentDialogMaxWidth"] = 680d;
        form.ReadyChanged += ready => dialog.IsPrimaryButtonEnabled = ready;
        dialog.PrimaryButtonClick += async (_, args) =>
        {
            var deferral = args.GetDeferral();
            try { added = await station.Host.Call<string>("members.add", form.Answer); }
            catch (HostException error)
            {
                // The banner of the window is behind the dialog.
                args.Cancel = true;
                form.ProblemText.Text = Workstation.Words(error);
                form.ProblemText.Visibility = Visibility.Visible;
            }
            deferral.Complete();
        };
        return await Dialogs.Show(dialog, root) == ContentDialogResult.Primary ? added : null;
    }

    object Answer => new { template = chosen?.Id, program = (string)ProgramBox.SelectedItem, name = NameBox.Text };

    void AddLook(ArtStore art, TemplateItem? template)
    {
        const double size = 56;
        UIElement face;
        if (template is not null)
        {
            var avatar = new StudioAvatar { HorizontalAlignment = HorizontalAlignment.Center };
            avatar.Set(art, new MemberLook(template.Id, template.Name, template.Color, template.Program, template.Art, null, null, template.Face, null), size, showsStatus: false);
            face = avatar;
        }
        else
        {
            face = blankFace = new Border
            {
                Width = size, Height = size, CornerRadius = new CornerRadius(size / 2),
                Child = new FontIcon { Glyph = "\uE710", FontSize = 20 },
            };
        }
        var name = template?.Name ?? T.Of("空白", "Blank");
        var program = template is null ? T.Of("自己設定", "Your own") : template.Planned ?? template.Program;
        var tile = new Button
        {
            Padding = new Thickness(6, 10, 6, 8), CornerRadius = new CornerRadius(12), HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch,
            VerticalContentAlignment = VerticalAlignment.Top,
            Content = new StackPanel
            {
                Spacing = 2,
                Children =
                {
                    face,
                    new TextBlock { Text = name, Style = Look("StudioBodyStrong"), TextAlignment = TextAlignment.Center, Margin = new Thickness(0, 6, 0, 0) },
                    // Two lines rather than a cut "DeepSeek Harn…".
                    new TextBlock { Text = program, Style = Look("StudioCaption"), TextAlignment = TextAlignment.Center, MaxLines = 2 },
                },
            },
        };
        AutomationProperties.SetName(tile, $"{name}，{program}");
        tile.Click += (_, _) => Choose(template);
        looks[tile] = template;
        Looks.Children.Add(tile);
    }

    static Style Look(string key) => (Style)Application.Current.Resources[key];

    void Choose(TemplateItem? template)
    {
        chosen = template;
        NameBox.Text = template?.Name ?? "";
        ProgramBox.SelectedItem = template?.Program ?? ((IReadOnlyList<string>)ProgramBox.ItemsSource)[0];
        Mark();
        ShowNotice();
    }

    void Mark()
    {
        if (blankFace is not null) blankFace.Background = StudioTheme.Brush(this, "StudioWellBrush");
        foreach (var (tile, template) in looks)
        {
            var isChosen = template == chosen;
            // Both edges are as wide, so choosing one moves nothing.
            tile.BorderThickness = new Thickness(2);
            tile.BorderBrush = !isChosen ? StudioTheme.Brush(this, "StudioHairlineBrush")
                : template is null ? StudioTheme.Brush(this, "StudioInkBrush") : new SolidColorBrush(StudioColors.ParseHex(template.Color));
            AutomationProperties.SetItemStatus(tile, isChosen ? T.Of("已選", "Chosen") : "");
        }
    }

    void ShowNotice()
    {
        NoticeBox.Visibility = chosen?.Planned is null ? Visibility.Collapsed : Visibility.Visible;
        if (chosen is not { Planned: { } planned } look) return;
        NoticeBox.Text = T.Of($"{look.Name} 原本是給 {planned} 的形象。AIROOM 還沒接上 {planned}，先由 {ProgramBox.SelectedItem} 代跑；接上之後可以在人物卡改過去。",
            $"{look.Name} is meant for {planned}. AIROOM doesn't run {planned} yet, so {ProgramBox.SelectedItem} stands in; switch on the card once it does.");
    }

    void OnProgramChanged(object sender, SelectionChangedEventArgs args) => ShowNotice();
    void OnNameChanged(object sender, TextChangedEventArgs args) => ReadyChanged?.Invoke(!string.IsNullOrWhiteSpace(NameBox.Text));
}
