using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace AIROOMApp.Controls;

public sealed class StudioRoomBackdrop : Grid
{
    readonly Image artwork = new() { Stretch = Stretch.UniformToFill };
    readonly Border tint = new();
    readonly Microsoft.UI.Dispatching.DispatcherQueueTimer timer;

    public StudioRoomBackdrop()
    {
        IsHitTestVisible = false;
        Children.Add(artwork);
        Children.Add(tint);
        timer = DispatcherQueue.CreateTimer();
        timer.Interval = TimeSpan.FromMinutes(5);
        timer.Tick += (_, _) => Refresh();
        Loaded += (_, _) => { Refresh(); timer.Start(); };
        Unloaded += (_, _) => timer.Stop();
        ActualThemeChanged += (_, _) => Refresh();
    }

    void Refresh()
    {
        var dark = ActualTheme != ElementTheme.Light;
        var path = new Uri("ms-appx:///Assets/" + Views.DashboardPage.BackdropFor(DateTime.Now));
        if (artwork.Source is not BitmapImage bitmap || bitmap.UriSource != path)
            artwork.Source = new BitmapImage(path);
        tint.Background = (Brush)Application.Current.Resources["StudioBackgroundBrush"];
        tint.Opacity = dark ? 0.76 : 0.62;
        artwork.Visibility = new Windows.UI.ViewManagement.AccessibilitySettings().HighContrast
            ? Visibility.Collapsed : Visibility.Visible;
    }
}
