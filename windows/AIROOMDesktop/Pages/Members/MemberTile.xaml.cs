using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>A member on the team's shelf. Pressing it shows their card below.</summary>
internal sealed partial class MemberTile : UserControl
{
    readonly ArtStore art = null!;
    readonly Action choose = null!;
    MemberLook? look;
    bool isChosen;

    public MemberTile(ArtStore art, Action choose)
    {
        InitializeComponent();
        (this.art, this.choose) = (art, choose);
    }

    public void Show(MemberCard card, bool isChosen)
    {
        this.isChosen = isChosen;
        if (card.Look != look) Portrait.Set(art, card.Look);
        look = card.Look;
        NameText.Text = card.Name.Text;
        ProgramText.Text = card.Program + (card.IsHidden ? T.Of(" · 人物卡已隱藏", " · Card hidden") : "") + (card.IsEnabled ? "" : T.Of(" · 已停用", " · Off"));
        QuoteText.Text = card.Quote;
        QuoteText.Visibility = card.Quote.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        Ring.BorderBrush = MemberColors.Brush(card.Look);
        Ring.Opacity = isChosen ? 1 : 0;
        AutomationProperties.SetName(Face, $"{card.Name.Text}，{ProgramText.Text}");
        AutomationProperties.SetItemStatus(Face, isChosen ? T.Of("正在編輯", "Being edited") : "");
    }

    void OnClick(object sender, RoutedEventArgs args) => choose();
    void OnPointerEntered(object sender, PointerRoutedEventArgs args) { if (!isChosen) Ring.Opacity = 0.5; }
    void OnPointerExited(object sender, PointerRoutedEventArgs args) => Ring.Opacity = isChosen ? 1 : 0;

    /// <summary>The empty place at the end of the shelf.</summary>
    public static Button ForNew(Action add)
    {
        var words = new StackPanel { Spacing = 10, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(16) };
        words.Children.Add(new FontIcon { Glyph = "\uE8FA", FontSize = 32 });
        words.Children.Add(new TextBlock { Text = T.Of("新增成員", "Add member"), Style = Look("StudioSectionTitle"), TextAlignment = TextAlignment.Center });
        words.Children.Add(new TextBlock
        {
            Text = T.Of("可套用 DS、Gemini、Kimi、GLM 等形象", "Start from DS, Gemini, Kimi, GLM and more"),
            Style = Look("StudioCaption"), TextAlignment = TextAlignment.Center,
        });
        var content = new Grid();
        // Inside the button, because a border cannot be dashed.
        var edge = new Rectangle { RadiusX = 16, RadiusY = 16, StrokeThickness = 1.2, StrokeDashArray = [5, 4], Opacity = 0.6 };
        void Paint() => edge.Stroke = StudioTheme.Brush(edge, "StudioAmberBrush");
        edge.Loaded += (_, _) => Paint();
        edge.ActualThemeChanged += (_, _) => Paint();
        content.Children.Add(edge);
        content.Children.Add(words);
        var tile = new Button
        {
            Style = Look("StudioQuietButton"), Content = content, Padding = new Thickness(0), BorderThickness = new Thickness(0), MinHeight = 250,
            CornerRadius = new CornerRadius(16), HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch,
        };
        AutomationProperties.SetName(tile, T.Of("新增成員", "Add member"));
        tile.Click += (_, _) => add();
        return tile;
    }

    static Style Look(string key) => (Style)Application.Current.Resources[key];
}

/// <summary>A member's own color, the way every part of the page uses it.</summary>
internal static class MemberColors
{
    public static Windows.UI.Color Of(MemberLook look) =>
        StudioColors.ParseHex(look.Color) is var color && color != default ? color : StudioColors.Orange;
    public static SolidColorBrush Brush(MemberLook look, byte alpha = 255) => new(StudioColors.WithAlpha(Of(look), alpha));
}
