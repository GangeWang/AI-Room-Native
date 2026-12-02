using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace AIROOMApp.Controls;

public sealed class StudioEmptyState : StackPanel
{
    readonly FontIcon icon = new() { FontSize = 48, HorizontalAlignment = HorizontalAlignment.Center, Opacity = 0.65 };
    readonly TextBlock heading = new() { TextAlignment = TextAlignment.Center, TextWrapping = TextWrapping.Wrap };
    readonly TextBlock description = new() { TextAlignment = TextAlignment.Center };

    public StudioEmptyState()
    {
        HorizontalAlignment = HorizontalAlignment.Center;
        VerticalAlignment = VerticalAlignment.Center;
        Margin = new Thickness(24);
        MaxWidth = 400;
        Spacing = 10;
        var resources = Application.Current.Resources;
        icon.Foreground = (Brush)resources["StudioMutedBrush"];
        heading.Style = (Style)resources["StudioSectionTitle"];
        description.Style = (Style)resources["StudioSubtitle"];
        Children.Add(icon);
        Children.Add(heading);
        Children.Add(description);
    }

    public string Glyph { get => icon.Glyph; set => icon.Glyph = value; }
    public string Heading { get => heading.Text; set => heading.Text = value; }
    public string Description { get => description.Text; set => description.Text = value; }
}
