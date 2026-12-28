using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace AIROOM.Desktop.Controls;

/// <summary>Tiles of equal width in as many columns as fit, each row as tall as its tallest tile.</summary>
public sealed class StudioTileGrid : Panel
{
    public double MinTileWidth { get; set; } = 170;
    public double MaxTileWidth { get; set; } = 260;
    public double Spacing { get; set; } = 16;

    (int Columns, double Width) Fit(double available)
    {
        if (!double.IsFinite(available)) return (Math.Max(1, Children.Count), MinTileWidth);
        var columns = Math.Max(1, (int)((available + Spacing) / (MinTileWidth + Spacing)));
        return (columns, Math.Max(0, Math.Min(MaxTileWidth, (available - (columns - 1) * Spacing) / columns)));
    }

    IEnumerable<UIElement[]> Rows(int columns) => Children.Where(child => child.Visibility == Visibility.Visible).Chunk(columns);

    protected override Size MeasureOverride(Size availableSize)
    {
        var (columns, width) = Fit(availableSize.Width);
        var (height, used) = (0d, 0);
        foreach (var row in Rows(columns))
        {
            foreach (var tile in row) tile.Measure(new Size(width, double.PositiveInfinity));
            height += row.Max(tile => tile.DesiredSize.Height) + (height > 0 ? Spacing : 0);
            used = Math.Max(used, row.Length);
        }
        return new Size(used * width + Math.Max(0, used - 1) * Spacing, height);
    }

    protected override Size ArrangeOverride(Size finalSize)
    {
        var (columns, width) = Fit(finalSize.Width);
        var y = 0d;
        foreach (var row in Rows(columns))
        {
            var height = row.Max(tile => tile.DesiredSize.Height);
            for (var column = 0; column < row.Length; column++) row[column].Arrange(new Rect(column * (width + Spacing), y, width, height));
            y += height + Spacing;
        }
        return finalSize;
    }
}
