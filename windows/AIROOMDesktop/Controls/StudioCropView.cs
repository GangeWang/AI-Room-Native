using System.Runtime.InteropServices.WindowsRuntime;
using AIROOM.Desktop.Backend;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace AIROOM.Desktop.Controls;

/// <summary>A round window onto a picture, for choosing an avatar. <see cref="StudioAvatar"/> cuts
/// one finished circle; this one follows the pointer, so it moves the whole picture behind the circle.</summary>
public sealed partial class StudioCropView : UserControl
{
    readonly Image image = new() { Stretch = Stretch.Fill };
    readonly double diameter;
    Windows.Foundation.Point start;

    /// <summary>The pointer moved this far since it was pressed. The first event of a drag is (0, 0).</summary>
    public event Action<double, double>? Dragged;

    public StudioCropView(double diameter, Windows.UI.Color color, bool isDraggable = false)
    {
        this.diameter = diameter;
        var canvas = new Canvas { Width = diameter, Height = diameter, Children = { image } };
        Width = Height = diameter;
        var round = new CornerRadius(diameter / 2);
        Content = new Grid
        {
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            Children =
            {
                new Border { CornerRadius = round, Background = new SolidColorBrush(StudioColors.WithAlpha(color, 36)), Child = canvas },
                new Border { CornerRadius = round, BorderBrush = new SolidColorBrush(StudioColors.WithAlpha(color, 178)), BorderThickness = new Thickness(isDraggable ? 2 : 1) },
            },
        };
        if (!isDraggable) return;
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.SizeAll);
        PointerPressed += (_, args) =>
        {
            if (!CapturePointer(args.Pointer)) return;
            start = args.GetCurrentPoint(this).Position;
            Dragged?.Invoke(0, 0);
        };
        PointerMoved += (_, args) =>
        {
            if (PointerCaptures is not { Count: > 0 }) return;
            var now = args.GetCurrentPoint(this).Position;
            Dragged?.Invoke(now.X - start.X, now.Y - start.Y);
        };
        PointerReleased += (_, args) => ReleasePointerCapture(args.Pointer);
    }

    public void Show(ImageSource picture, double width, double height, Face at)
    {
        image.Source = picture;
        (image.Width, image.Height) = (diameter * at.Zoom, diameter * at.Zoom * height / width);
        Canvas.SetLeft(image, diameter / 2 - at.X * image.Width);
        Canvas.SetTop(image, diameter / 2 - at.Y * image.Height);
    }

    /// <summary>The picture upright, and its size. Null when it cannot be drawn.</summary>
    public static async Task<(ImageSource Picture, double Width, double Height)?> Decode(byte[] data)
    {
        const double most = 2400;
        try
        {
            using var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(data.AsBuffer());
            stream.Seek(0);
            var decoder = await BitmapDecoder.CreateAsync(stream);
            var scale = Math.Min(1, most / Math.Max(decoder.PixelWidth, decoder.PixelHeight));
            var smaller = new BitmapTransform
            {
                ScaledWidth = (uint)Math.Max(1, decoder.PixelWidth * scale), ScaledHeight = (uint)Math.Max(1, decoder.PixelHeight * scale),
                InterpolationMode = BitmapInterpolationMode.Fant,
            };
            var bitmap = await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, smaller,
                ExifOrientationMode.RespectExifOrientation, ColorManagementMode.ColorManageToSRgb);
            var source = new SoftwareBitmapSource();
            await source.SetBitmapAsync(bitmap);
            return (source, bitmap.PixelWidth, bitmap.PixelHeight);
        }
        catch (Exception error) { Log.Write($"crop FAIL 0x{error.HResult:X8} {error.GetType().Name}"); return null; }
    }
}
