using System.Runtime.InteropServices.WindowsRuntime;
using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Windows.Graphics.Imaging;

namespace AIROOM.Desktop.Controls;

/// <summary>A picture behind a card's words, fading into the card from the left so the words
/// always sit on a calm field. The fade is mixed into the pixels: a see-through gradient or
/// opacity over the picture draws hairline seams across it.</summary>
public sealed partial class StudioBackdrop : Grid
{
    const int PixelWidth = 1100;
    /// <summary>How much of the card covers the picture, from the left edge to the right.</summary>
    static readonly (double At, double Cover)[] Fade = [(0, 1), (0.42, 0.92), (0.78, 0.35), (1, 0.15)];

    readonly Rectangle face = new() { RadiusX = 15, RadiusY = 15 };
    string file = "", drawn = "";

    public StudioBackdrop()
    {
        AutomationProperties.SetAccessibilityView(this, AccessibilityView.Raw);
        Children.Add(face);
        ActualThemeChanged += (_, _) => Draw();
        Loaded += (_, _) => Draw();
    }

    /// <summary>`picture` is a file that ships with the app.</summary>
    public void Show(string picture)
    {
        file = picture;
        Draw();
    }

    async void Draw()
    {
        var surface = StudioTheme.Color(this, "StudioSurfaceColor");
        var strength = ActualTheme == ElementTheme.Dark ? 0.55 : 0.7;
        var wanted = $"{file}:{surface}:{strength}";
        if (wanted == drawn || ArtStore.Image(file) is not { } data) return;
        drawn = wanted;
        try
        {
            using var stream = new MemoryStream(data);
            var decoder = await BitmapDecoder.CreateAsync(stream.AsRandomAccessStream());
            var height = (int)Math.Round(PixelWidth * (double)decoder.PixelHeight / decoder.PixelWidth);
            var pixels = (await decoder.GetPixelDataAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore,
                new BitmapTransform { ScaledWidth = PixelWidth, ScaledHeight = (uint)height, InterpolationMode = BitmapInterpolationMode.Fant },
                ExifOrientationMode.IgnoreExifOrientation, ColorManagementMode.ColorManageToSRgb)).DetachPixelData();
            var weights = Enumerable.Range(0, PixelWidth).Select(x => strength * (1 - CoverAt(x / (PixelWidth - 1.0)))).ToArray();
            byte[] under = [surface.B, surface.G, surface.R];
            for (var at = 0; at < pixels.Length; at += 4)
            {
                var weight = weights[at / 4 % PixelWidth];
                for (var channel = 0; channel < 3; channel++)
                    pixels[at + channel] = (byte)Math.Round(under[channel] + (pixels[at + channel] - under[channel]) * weight);
                pixels[at + 3] = 255;
            }
            // A newer picture or theme was asked for while this one was being mixed.
            if (wanted != drawn) return;
            var bitmap = new WriteableBitmap(PixelWidth, height);
            using (var buffer = bitmap.PixelBuffer.AsStream()) buffer.Write(pixels, 0, pixels.Length);
            face.Fill = new ImageBrush { ImageSource = bitmap, Stretch = Stretch.UniformToFill };
        }
        catch (Exception error) { Log.Write($"backdrop FAIL 0x{error.HResult:X8} {error.GetType().Name}"); }
    }

    static double CoverAt(double x)
    {
        var next = Array.FindIndex(Fade, stop => stop.At >= x);
        if (next <= 0) return Fade[next < 0 ? ^1 : 0].Cover;
        var (from, to) = (Fade[next - 1], Fade[next]);
        return from.Cover + (to.Cover - from.Cover) * (x - from.At) / (to.At - from.At);
    }
}
