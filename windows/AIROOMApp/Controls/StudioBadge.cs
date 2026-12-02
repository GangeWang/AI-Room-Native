using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;
using Windows.UI.ViewManagement;

namespace AIROOMApp.Controls;

internal static class StudioBadge
{
    static readonly AccessibilitySettings Accessibility = new();

    internal static Border Create(string caption, Color tint, double dotSize = 6)
    {
        var resources = Application.Current.Resources;
        var ink = (Brush)resources["StudioInkBrush"];
        var accent = Accessibility.HighContrast ? ink : new SolidColorBrush(tint);
        var label = new TextBlock
        {
            Text = caption, FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center, Foreground = ink,
        };
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
        row.Children.Add(new Ellipse { Width = dotSize, Height = dotSize, Fill = accent, VerticalAlignment = VerticalAlignment.Center });
        row.Children.Add(label);
        return new Border
        {
            Child = row, Padding = new Thickness(9, 4, 9, 4), CornerRadius = new CornerRadius(20),
            VerticalAlignment = VerticalAlignment.Center, BorderThickness = new Thickness(1),
            Background = Accessibility.HighContrast ? (Brush)resources["StudioWellBrush"]
                : new SolidColorBrush(StudioColors.WithAlpha(tint, 31)),
            BorderBrush = Accessibility.HighContrast ? (Brush)resources["StudioBorderBrush"]
                : new SolidColorBrush(StudioColors.WithAlpha(tint, 64)),
        };
    }
}
