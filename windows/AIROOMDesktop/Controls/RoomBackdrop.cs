using System.Runtime.InteropServices.WindowsRuntime;
using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.UI.ViewManagement;

namespace AIROOM.Desktop.Controls;

/// <summary>The studio at this time of day behind a conversation, faint enough to read in front of. It is mixed
/// into the page's color pixel by pixel, for the reason given at <see cref="StudioBackdrop"/>.</summary>
public sealed partial class RoomBackdrop : Grid
{
    const int PixelWidth = 1100;
    static readonly Dictionary<string, WriteableBitmap> Mixed = [];

    readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromMinutes(1) };
    string drawn = "";

    public RoomBackdrop()
    {
        AutomationProperties.SetAccessibilityView(this, AccessibilityView.Raw);
        IsHitTestVisible = false;
        clock.Tick += (_, _) => Draw();
        ActualThemeChanged += (_, _) => Draw();
        Loaded += (_, _) => { Draw(); clock.Start(); };
        Unloaded += (_, _) => clock.Stop();
    }

    static string PictureAt(int hour) => hour switch
    {
        >= 5 and < 11 => "morning.webp",
        >= 11 and < 17 => "afternoon.webp",
        >= 17 and < 21 => "evening.webp",
        _ => "night.webp",
    };

    async void Draw()
    {
        var ground = StudioTheme.Color(this, "StudioBackgroundColor");
        var file = PictureAt(DateTime.Now.Hour);
        // Someone who asked Windows for high contrast needs a plain ground.
        var wanted = new AccessibilitySettings().HighContrast ? "plain" : $"{file}:{ground}";
        if (wanted == drawn) return;
        drawn = wanted;
        if (wanted == "plain") { Background = null; return; }
        if (!Mixed.TryGetValue(wanted, out var picture))
        {
            // As on the Mac: the picture at 34 or 38 %, and the page's color over it again.
            if (ArtStore.Image(file) is not { } data || await Mix(data, ground, ActualTheme == ElementTheme.Dark ? 0.245 : 0.23) is not { } made) return;
            Mixed[wanted] = picture = made;
        }
        // The hour or the theme changed while this one was being mixed.
        if (wanted == drawn) Background = new ImageBrush { ImageSource = picture, Stretch = Stretch.UniformToFill };
    }

    static async Task<WriteableBitmap?> Mix(byte[] data, Windows.UI.Color ground, double strength)
    {
        try
        {
            using var stream = new MemoryStream(data);
            var decoder = await BitmapDecoder.CreateAsync(stream.AsRandomAccessStream());
            var height = (int)Math.Round(PixelWidth * (double)decoder.PixelHeight / decoder.PixelWidth);
            var pixels = (await decoder.GetPixelDataAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore,
                new BitmapTransform { ScaledWidth = PixelWidth, ScaledHeight = (uint)height, InterpolationMode = BitmapInterpolationMode.Fant },
                ExifOrientationMode.IgnoreExifOrientation, ColorManagementMode.ColorManageToSRgb)).DetachPixelData();
            byte[] under = [ground.B, ground.G, ground.R];
            for (var at = 0; at < pixels.Length; at += 4)
            {
                for (var channel = 0; channel < 3; channel++)
                    pixels[at + channel] = (byte)Math.Round(under[channel] + (pixels[at + channel] - under[channel]) * strength);
                pixels[at + 3] = 255;
            }
            var bitmap = new WriteableBitmap(PixelWidth, height);
            using (var buffer = bitmap.PixelBuffer.AsStream()) buffer.Write(pixels, 0, pixels.Length);
            return bitmap;
        }
        catch (Exception error) { Log.Write($"backdrop FAIL 0x{error.HResult:X8} {error.GetType().Name}"); return null; }
    }
}
