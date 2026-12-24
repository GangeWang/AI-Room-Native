using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace AIROOM.Desktop.Controls;

/// <summary>Wraps controls at their natural widths, respecting the space offered by their parent.</summary>
public sealed class StudioWrapPanel : Panel
{
    public double Spacing { get; init; } = 8;

    protected override Size MeasureOverride(Size availableSize) => Layout(availableSize.Width, false);
    protected override Size ArrangeOverride(Size finalSize)
    {
        Layout(finalSize.Width, true);
        return finalSize;
    }

    Size Layout(double availableWidth, bool arrange)
    {
        var x = 0d;
        var y = 0d;
        var lineHeight = 0d;
        var usedWidth = 0d;
        foreach (var child in Children)
        {
            if (child.Visibility == Visibility.Collapsed) continue;
            if (!arrange) child.Measure(new Size(availableWidth, double.PositiveInfinity));
            var width = Math.Min(child.DesiredSize.Width, availableWidth);
            var height = child.DesiredSize.Height;
            if (x > 0 && x + Spacing + width > availableWidth)
            {
                y += lineHeight + Spacing;
                x = 0;
                lineHeight = 0;
            }
            if (x > 0) x += Spacing;
            if (arrange) child.Arrange(new Rect(x, y, width, height));
            x += width;
            lineHeight = Math.Max(lineHeight, height);
            usedWidth = Math.Max(usedWidth, x);
        }
        return new Size(usedWidth, y + lineHeight);
    }
}
