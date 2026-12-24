using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace AIROOM.Desktop.Controls;

/// <summary>A bar of what is left, out of 100. Orange when little is left; the number is
/// always written beside it, so the color is not the only sign.</summary>
public sealed partial class StudioMeter : Grid
{
    readonly Border track = new() { CornerRadius = new CornerRadius(4) };
    readonly Border fill = new() { CornerRadius = new CornerRadius(4), HorizontalAlignment = HorizontalAlignment.Left };
    double left;

    public StudioMeter()
    {
        Height = 8;
        Children.Add(track);
        Children.Add(fill);
        SizeChanged += (_, _) => Draw();
        ActualThemeChanged += (_, _) => Draw();
        Loaded += (_, _) => Draw();
    }

    public void Set(double remaining, string name)
    {
        left = Math.Clamp(remaining, 0, 100);
        AutomationProperties.SetName(this, name);
        Draw();
    }

    void Draw()
    {
        track.Background = StudioTheme.Brush(this, "StudioHairlineBrush");
        fill.Background = StudioTheme.Brush(this, left <= 20 ? "StudioOrangeBrush" : "StudioMossBrush");
        fill.Width = Math.Max(0, ActualWidth * left / 100);
    }
}
