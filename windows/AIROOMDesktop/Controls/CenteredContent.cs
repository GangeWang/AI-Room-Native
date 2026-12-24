using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace AIROOM.Desktop.Controls;

/// <summary>Gives the content a full-width slot up to the requested reading width.</summary>
public sealed class CenteredContent : Panel
{
    public static readonly DependencyProperty ContentWidthProperty = DependencyProperty.Register(
        nameof(ContentWidth), typeof(double), typeof(CenteredContent),
        new PropertyMetadata(double.PositiveInfinity, (sender, _) => ((CenteredContent)sender).InvalidateMeasure()));

    public double ContentWidth
    {
        get => (double)GetValue(ContentWidthProperty);
        set => SetValue(ContentWidthProperty, value);
    }

    protected override Size MeasureOverride(Size availableSize)
    {
        var space = new Size(Math.Min(availableSize.Width, ContentWidth), availableSize.Height);
        var desired = new Size();
        foreach (var child in Children)
        {
            child.Measure(space);
            desired.Width = Math.Max(desired.Width, child.DesiredSize.Width);
            desired.Height = Math.Max(desired.Height, child.DesiredSize.Height);
        }
        desired.Width = double.IsFinite(space.Width) ? space.Width : desired.Width;
        return desired;
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        var width = Math.Min(finalSize.Width, ContentWidth);
        var bounds = new Rect((finalSize.Width - width) / 2, 0, width, finalSize.Height);
        foreach (var child in Children)
            child.Arrange(bounds);
        return finalSize;
    }
}
