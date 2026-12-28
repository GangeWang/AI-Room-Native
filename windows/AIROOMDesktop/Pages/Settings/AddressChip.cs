using AIROOM.Desktop.Backend;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Pages.Settings;

/// <summary>A member and what they call the owner.</summary>
sealed partial class AddressChip : ContentControl
{
    readonly StudioAvatar avatar = new() { Width = 24, Height = 24 };
    readonly TextBlock words = new() { VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.NoWrap };

    public AddressChip()
    {
        IsTabStop = false;
        words.Style = (Style)Application.Current.Resources["StudioCaption"];
        Content = new Border
        {
            Style = (Style)Application.Current.Resources["StudioWell"], CornerRadius = new CornerRadius(15), Padding = new Thickness(3, 3, 12, 3),
            Child = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { avatar, words } },
        };
    }

    public void Show(ArtStore art, MemberAddress entry)
    {
        avatar.Set(art, entry.Look, 24, showsStatus: false);
        words.Text = T.Of($"{entry.Look.Name}：「{entry.Address}」", $"{entry.Look.Name}: “{entry.Address}”");
    }
}
