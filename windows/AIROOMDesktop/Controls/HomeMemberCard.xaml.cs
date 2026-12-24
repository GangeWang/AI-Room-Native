using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;

namespace AIROOM.Desktop.Controls;

/// <summary>A member on the home page. `HomePage.Card` in AIROOMHostKit.</summary>
public sealed record HomeCard(MemberLook Look, bool IsBusy, bool IsEnabled, string? Motto);

/// <summary>The portrait in relief over name, state and the way to the desk.
/// The face opens the member card, as on the Mac.</summary>
public sealed partial class HomeMemberCard : UserControl
{
    const double FrameWidth = 194, FrameHeight = 232;

    readonly StudioCardPortrait portrait = new() { ShowRelief = true, Width = FrameWidth, Height = FrameHeight };
    HomeCard? card;

    public event Action<string>? ProfileRequested;
    public event Action<string>? DeskRequested;

    public HomeMemberCard()
    {
        InitializeComponent();
        Face.Content = portrait;
        PointerEntered += (_, _) => Frame.BorderBrush = card is null ? Frame.BorderBrush : new SolidColorBrush(StudioColors.ParseHex(card.Look.Color));
        PointerExited += (_, _) => Frame.ClearValue(Border.BorderBrushProperty);
        // The relief and the dot take their colors in code.
        ActualThemeChanged += (_, _) => { portrait.InvalidateRender(); ColorDot(); };
        Loaded += (_, _) => { portrait.InvalidateRender(); ColorDot(); };
    }

    public void Set(ArtStore art, HomeCard value)
    {
        var redraw = card?.Look != value.Look;
        card = value;
        var look = value.Look;
        if (redraw) portrait.Set(art, look);
        NameText.Text = look.Name;
        ProgramText.Text = look.Executor;
        Mark.Set(look.Executor, 14);
        ToolTipService.SetToolTip(Chip, look.Executor);
        AutomationProperties.SetName(Chip, look.Executor);
        ShrinkChip();
        StatusText.Text = value.IsBusy ? T.Of("正在工作", "Working")
            : !value.IsEnabled ? T.Of("尚未啟用", "Disabled") : T.Of("準備就緒時可以接收訊息", "Available for new tasks");
        MottoText.Text = value.Motto ?? "";
        MottoText.Visibility = string.IsNullOrEmpty(value.Motto) ? Visibility.Collapsed : Visibility.Visible;
        ProfileButton.Content = T.Of("人物卡", "Profile");
        DeskText.Text = T.Of("前往工位", "Open desk");
        DeskButton.IsEnabled = value.IsEnabled;
        var profile = T.Of($"{look.Name} 的人物卡", $"{look.Name}'s card");
        AutomationProperties.SetName(Face, profile);
        AutomationProperties.SetName(ProfileButton, profile);
        AutomationProperties.SetName(DeskButton, T.Of($"前往 {look.Name} 的工位", $"Open {look.Name}'s desk"));
        ColorDot();
    }

    /// <summary>The name wins the space: beside a long one the program shrinks to its mark.</summary>
    void ShrinkChip()
    {
        ProgramText.Visibility = Visibility.Visible;
        var room = new Size(double.PositiveInfinity, double.PositiveInfinity);
        NameText.Measure(room);
        ProgramText.Measure(room);
        // Inside the card: its padding, the dot, two gaps and the chip around the text.
        var fits = NameText.DesiredSize.Width + ProgramText.DesiredSize.Width <= FrameWidth - 32 - 8 - 16 - 28;
        ProgramText.Visibility = fits ? Visibility.Visible : Visibility.Collapsed;
    }

    void ColorDot()
    {
        if (card is not null) Dot.Fill = StudioTheme.Brush(this, card.IsBusy ? "StudioOrangeBrush" : "StudioMossBrush");
    }

    void OnProfile(object sender, RoutedEventArgs args) { if (card is not null) ProfileRequested?.Invoke(card.Look.Id); }
    void OnDesk(object sender, RoutedEventArgs args) { if (card is not null) DeskRequested?.Invoke(card.Look.Id); }
}
