using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;

namespace AIROOM.Desktop.Controls;

/// <summary>Members as faces with their names; the chosen ones have a ring and a check mark in their color.</summary>
public sealed partial class StudioMemberPicker : UserControl
{
    readonly StudioWrapPanel faces = new() { Spacing = 4 };
    readonly HashSet<string> chosen = [];
    IReadOnlyList<MemberLook> looks = [];

    public StudioMemberPicker()
    {
        IsTabStop = false;
        Content = faces;
        ActualThemeChanged += (_, _) => { foreach (var face in faces.Children.OfType<ToggleButton>()) Paint(face); };
    }

    public event Action? Changed;

    /// <summary>In the order they are shown.</summary>
    public IReadOnlyList<string> Chosen => [.. looks.Select(look => look.Id).Where(chosen.Contains)];

    public void Show(ArtStore art, IReadOnlyList<MemberLook> looks, IEnumerable<string>? chosen = null)
    {
        if (chosen is not null) { this.chosen.Clear(); this.chosen.UnionWith(chosen); }
        if (chosen is null && looks.SequenceEqual(this.looks)) return;
        this.looks = looks;
        faces.Children.Clear();
        foreach (var look in looks) faces.Children.Add(Face(art, look));
        Changed?.Invoke();
    }

    ToggleButton Face(ArtStore art, MemberLook look)
    {
        var color = StudioColors.ParseHex(look.Color) is var own && own != default ? own : StudioColors.Orange;
        var avatar = new StudioAvatar { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        avatar.Set(art, look, 40, showsStatus: false);
        var ring = new Border { Width = 48, Height = 48, CornerRadius = new CornerRadius(24), BorderThickness = new Thickness(2), BorderBrush = new SolidColorBrush(color), Child = avatar };
        var check = new Border
        {
            Width = 18, Height = 18, CornerRadius = new CornerRadius(9), Background = new SolidColorBrush(color),
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom,
            Child = new FontIcon { Glyph = "\uE73E", FontSize = 10, Foreground = new SolidColorBrush(Microsoft.UI.Colors.White) },
        };
        var face = new ToggleButton
        {
            IsChecked = chosen.Contains(look.Id), Width = 88, Padding = new Thickness(4, 6, 4, 6), CornerRadius = new CornerRadius(12), BorderThickness = new Thickness(0),
            Tag = (ring, check),
            Content = new StackPanel
            {
                Spacing = 4,
                Children =
                {
                    new Grid { Width = 48, Height = 48, Children = { ring, check } },
                    new TextBlock
                    {
                        Text = look.Name, Style = (Style)Application.Current.Resources["StudioCaption"], TextAlignment = TextAlignment.Center,
                        TextWrapping = TextWrapping.NoWrap, TextTrimming = TextTrimming.CharacterEllipsis,
                    },
                },
            },
        };
        // The check mark says it; a filled button would hide the faces.
        foreach (var state in new[] { "", "PointerOver", "Pressed" })
        {
            face.Resources["ToggleButtonBackground" + state] = face.Resources["ToggleButtonBackgroundChecked" + state] = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
            face.Resources["ToggleButtonBorderBrushChecked" + state] = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        }
        AutomationProperties.SetName(face, look.Name);
        ToolTipService.SetToolTip(face, look.Name);
        face.Checked += (_, _) => Choose(true);
        face.Unchecked += (_, _) => Choose(false);
        face.Loaded += (_, _) => Paint(face);
        return face;

        void Choose(bool isChosen)
        {
            if (isChosen) chosen.Add(look.Id); else chosen.Remove(look.Id);
            Paint(face);
            Changed?.Invoke();
        }
    }

    static void Paint(ToggleButton face)
    {
        var (ring, check) = ((Border, Border))face.Tag;
        var isChosen = face.IsChecked == true;
        ring.BorderThickness = new Thickness(isChosen ? 2 : 0);
        ring.Child.Opacity = isChosen ? 1 : 0.55;
        check.Visibility = isChosen ? Visibility.Visible : Visibility.Collapsed;
    }
}
