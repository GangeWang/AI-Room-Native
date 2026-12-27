using AIROOM.Desktop;
using AIROOM.Desktop.Controls;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Foundation;

namespace AIROOM.Pictures;

/// Check actual WinUI positions within each OBS row, including when controls
/// move onto separate lines or a password action is hidden.
internal static class WrapPanelChecks
{
    // Keep the initial view for the other stage samples. These two show
    // the OBS controls under test even in the shortest preview.
    internal static async Task PositionBroadcast(FrameworkElement root, string sample)
    {
        if (sample is not ("live-stage" or "live-stage-english")) return;
        var page = (FrameworkElement)((Frame)root.FindName("ContentFrame")).Content;
        var studio = (UserControl)page.FindName("Studio");
        var scroll = (ScrollViewer)studio.Content;
        var broadcast = (FrameworkElement)studio.FindName("Broadcast");
        var first = Bounds(scroll, (FrameworkElement)broadcast.FindName("Apply"));
        var last = Bounds(scroll, (FrameworkElement)broadcast.FindName("Output"));
        var top = Math.Clamp(scroll.VerticalOffset + (first.Top + last.Bottom - scroll.ActualHeight) / 2,
            0, scroll.ScrollableHeight);
        scroll.ChangeView(null, top, null, disableAnimation: true);
        for (var i = 0; i < 20 && Math.Abs(scroll.VerticalOffset - top) > 1; i++) await Task.Delay(20);
        scroll.UpdateLayout();
        foreach (var name in new[] { "Apply", "ClearSecret", "OutputTitle", "Output" })
        {
            var item = (FrameworkElement)broadcast.FindName(name);
            if (item.Visibility != Visibility.Visible) continue;
            var area = Bounds(scroll, item);
            if (area.Top < -1 || area.Bottom > scroll.ActualHeight + 1 || area.Left < -1 || area.Right > scroll.ActualWidth + 1)
                throw new InvalidOperationException($"The OBS control {name} is clipped in {sample}.");
        }
    }

    internal static void Verify(FrameworkElement root, string sample)
    {
        if (!sample.StartsWith("live-stage", StringComparison.Ordinal)) return;
        var page = (FrameworkElement)((Frame)root.FindName("ContentFrame")).Content;
        var studio = (FrameworkElement)page.FindName("Studio");
        var broadcast = (FrameworkElement)studio.FindName("Broadcast");
        List<string> failures = [];
        int compared = 0;
        Compare("OutputTitle", "Output");
        Compare("Output", "Notes");
        Compare("Apply", "ClearSecret");
        if (compared == 0 || failures.Count > 0)
            throw new InvalidOperationException($"OBS row alignment in {sample}: {string.Join(", ", failures)}");
        VerifyMixedRows();

        void Compare(string name, string peer)
        {
            var a = (FrameworkElement)broadcast.FindName(name);
            var b = (FrameworkElement)broadcast.FindName(peer);
            if (a.Visibility == Visibility.Collapsed || b.Visibility == Visibility.Collapsed) return;
            var first = Bounds(broadcast, a);
            var second = Bounds(broadcast, b);
            if (first.Height <= 0 || second.Height <= 0) throw new InvalidOperationException($"No size for {name}/{peer}.");
            if (first.Top >= second.Bottom || second.Top >= first.Bottom) return;
            ++compared;
            double delta = Math.Abs((first.Top + first.Bottom - second.Top - second.Bottom) / 2);
            Log.Write($"OBS {sample} {name}/{peer} centres differ by {delta:F2} DIP.");
            if (delta > 1) failures.Add($"{name}/{peer} ({delta:F2})");
        }
    }

    static Rect Bounds(FrameworkElement parent, FrameworkElement child) =>
        child.TransformToVisual(parent).TransformBounds(new Rect(0, 0, child.ActualWidth, child.ActualHeight));

    static void VerifyMixedRows()
    {
        var row = new StudioWrapPanel { Spacing = 6 };
        var top = new Border { Width = 20, Height = 12, VerticalAlignment = VerticalAlignment.Top };
        var middle = new Border { Width = 20, Height = 12, VerticalAlignment = VerticalAlignment.Center };
        var bottom = new Border { Width = 20, Height = 12, VerticalAlignment = VerticalAlignment.Bottom };
        var hidden = new Border { Width = 60, Height = 60, Visibility = Visibility.Collapsed };
        var tall = new Border { Width = 20, Height = 30 };
        var next = new Border { Width = 60, Height = 10, VerticalAlignment = VerticalAlignment.Center };
        foreach (var child in new[] { top, hidden, middle, bottom, tall, next }) row.Children.Add(child);
        row.Measure(new Size(98, double.PositiveInfinity));
        row.Arrange(new Rect(0, 0, 98, row.DesiredSize.Height));
        row.UpdateLayout();
        var actual = new[] { Bounds(row, top).Top, Bounds(row, middle).Top, Bounds(row, bottom).Top,
            Bounds(row, next).Top, Bounds(row, next).Left, row.DesiredSize.Height };
        double[] expected = [0, 9, 18, 36, 0, 46];
        if (actual.Where((value, i) => Math.Abs(value - expected[i]) > 1).Any())
            throw new InvalidOperationException($"Mixed row alignment: {string.Join(", ", actual)}.");
    }
}
