using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace AIROOM.Desktop.Controls;

/// <summary>Keep a pair of controls at their natural width. If they cannot
/// share a row, put the actions below the content instead of clipping it.</summary>
public sealed class StudioActionRow : Panel
{
    const double Spacing = 8;

    protected override Size MeasureOverride(Size availableSize)
    {
        if (Children.Count != 2) return default;
        var space = new Size(availableSize.Width, double.PositiveInfinity);
        foreach (var child in Children) child.Measure(space);
        var first = Children[0].DesiredSize;
        var last = Children[1].DesiredSize;
        var together = first.Width + Spacing + last.Width;
        var height = together > availableSize.Width
            ? first.Height + Spacing + last.Height
            : Math.Max(first.Height, last.Height);
        return new Size(Math.Min(availableSize.Width, together), height);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        if (Children.Count != 2) return finalSize;
        var first = Children[0].DesiredSize;
        var last = Children[1].DesiredSize;
        if (first.Width + Spacing + last.Width > finalSize.Width)
        {
            Children[0].Arrange(new Rect(0, 0, finalSize.Width, first.Height));
            Children[1].Arrange(new Rect(0, first.Height + Spacing, finalSize.Width, last.Height));
        }
        else
        {
            Children[0].Arrange(new Rect(0, 0, finalSize.Width - last.Width - Spacing, finalSize.Height));
            Children[1].Arrange(new Rect(finalSize.Width - last.Width, 0, last.Width, finalSize.Height));
        }
        return finalSize;
    }
}
