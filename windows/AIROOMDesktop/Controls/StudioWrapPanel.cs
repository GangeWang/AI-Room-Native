using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace AIROOM.Desktop.Controls;

/// <summary>Wraps controls at their natural widths, respecting the space offered by their parent.</summary>
public sealed class StudioWrapPanel : Panel
{
    public double Spacing { get; set; } = 8;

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
        var first = 0;
        for (var i = 0; i < Children.Count; i++)
        {
            var child = Children[i];
            if (child.Visibility == Visibility.Collapsed) continue;
            if (!arrange) child.Measure(new Size(availableWidth, double.PositiveInfinity));
            var width = Math.Min(child.DesiredSize.Width, availableWidth);
            var height = child.DesiredSize.Height;
            if (x > 0 && x + Spacing + width > availableWidth)
            {
                if (arrange) ArrangeRow(first, i, y, lineHeight, availableWidth);
                first = i;
                y += lineHeight + Spacing;
                x = 0;
                lineHeight = 0;
            }
            if (x > 0) x += Spacing;
            x += width;
            lineHeight = Math.Max(lineHeight, height);
            usedWidth = Math.Max(usedWidth, x);
        }
        if (arrange) ArrangeRow(first, Children.Count, y, lineHeight, availableWidth);
        return new Size(usedWidth, y + lineHeight);
    }

    // Give WinUI the whole row as each child's layout slot. It then applies
    // VerticalAlignment, margins and explicit heights using the tallest sibling.
    void ArrangeRow(int first, int end, double y, double height, double availableWidth)
    {
        var x = 0d;
        for (var i = first; i < end; i++)
        {
            var child = Children[i];
            if (child.Visibility == Visibility.Collapsed) continue;
            if (x > 0) x += Spacing;
            var width = Math.Min(child.DesiredSize.Width, availableWidth);
            child.Arrange(new Rect(x, y, width, height));
            x += width;
        }
    }
}
