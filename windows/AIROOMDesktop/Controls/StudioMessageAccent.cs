using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;

namespace AIROOM.Desktop.Controls;

internal static class StudioMessageAccent
{
    public static Grid Attach(FrameworkElement content, Color? tint)
    {
        var layout = new Grid { ColumnSpacing = 8 };
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(3) });
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        layout.Children.Add(new Rectangle
        {
            Fill = new SolidColorBrush(tint ?? (Color)Application.Current.Resources["StudioSlateColor"]),
            RadiusX = 2,
            RadiusY = 2,
        });
        Grid.SetColumn(content, 1);
        layout.Children.Add(content);
        return layout;
    }
}
