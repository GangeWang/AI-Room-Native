using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Pages.Command;

/// <summary>Who takes part: faces to switch on and off. They go on in a new line instead of hiding past an edge.</summary>
internal sealed partial class CommandMemberPicker : UserControl
{
    const double Face = 44;
    readonly StudioWrapPanel panel = new() { Spacing = 10 };
    readonly Dictionary<string, ToggleButton> tokens = [];

    public CommandMemberPicker()
    {
        IsTabStop = false;
        Content = panel;
    }

    public event Action? Changed;

    public IReadOnlyList<string> Chosen => [.. tokens.Where(token => token.Value.IsChecked == true).Select(token => token.Key)];

    public void Show(ArtStore art, IReadOnlyList<RoomOffer.Member> members, IReadOnlyList<string> chosen)
    {
        panel.Children.Clear();
        tokens.Clear();
        foreach (var member in members)
        {
            var token = Token(art, member.Look);
            token.IsChecked = chosen.Contains(member.Look.Id);
            tokens[member.Look.Id] = token;
            panel.Children.Add(token);
        }
    }

    ToggleButton Token(ArtStore art, MemberLook look)
    {
        var color = StudioColors.ParseHex(look.Color) is var own && own != default ? own : StudioColors.Orange;
        var avatar = new StudioAvatar { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        avatar.Set(art, look, Face, showsStatus: false);
        var ring = new Border { Width = Face + 6, Height = Face + 6, CornerRadius = new CornerRadius(Face / 2 + 3), BorderThickness = new Thickness(2), BorderBrush = new SolidColorBrush(color) };
        var check = new Border
        {
            Width = 18, Height = 18, CornerRadius = new CornerRadius(9), Background = new SolidColorBrush(color), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom,
            Child = new FontIcon { Glyph = "\uE73E", FontSize = 10, Foreground = new SolidColorBrush(Microsoft.UI.Colors.White) },
        };
        var token = new ToggleButton
        {
            Width = 82, Padding = new Thickness(4, 6, 4, 6), BorderThickness = new Thickness(0), CornerRadius = new CornerRadius(10),
            Content = new StackPanel
            {
                Spacing = 4,
                Children =
                {
                    new Grid { Width = Face + 6, Height = Face + 6, Children = { avatar, ring, check } },
                    new TextBlock { Text = look.Name, Style = CommandLook.Style("StudioCaption"), TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis },
                },
            },
        };
        // The ring and the check mark say who is in; a filled button would hide the face's color.
        foreach (var state in new[] { "", "PointerOver", "Pressed" })
        {
            token.Resources["ToggleButtonBackground" + state] = token.Resources["ToggleButtonBackgroundChecked" + state] =
                state.Length == 0 ? new SolidColorBrush(Microsoft.UI.Colors.Transparent) : new SolidColorBrush(StudioColors.WithAlpha(color, 26));
        }
        AutomationProperties.SetName(token, look.Name);
        ToolTipService.SetToolTip(token, $"{look.Name} · {look.Executor}");
        void Paint()
        {
            var isIn = token.IsChecked == true;
            ring.Opacity = check.Opacity = isIn ? 1 : 0;
            avatar.Opacity = isIn ? 1 : 0.55;
        }
        token.Checked += (_, _) => { Paint(); Changed?.Invoke(); };
        token.Unchecked += (_, _) => { Paint(); Changed?.Invoke(); };
        Paint();
        return token;
    }
}
