using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace AIROOMApp.Controls;

/// <summary>A decoded artwork and its pixel size, for views that place the
/// full picture themselves.</summary>
public sealed record StudioArtImage(ImageSource Source, int Width, int Height, ImageSource? Relief = null);

public interface IStudioArtRequester
{
    void InvalidateRender();
}

/// <summary>Full artwork decode cache shared by the card views. The same
/// worker-thread rules as the avatar apply: the WinRT imaging types are
/// thread-agnostic, the WriteableBitmap is built on the UI thread, and
/// requesters that asked while a decode was running are repainted when it
/// lands.</summary>
public static class StudioArt
{
    const int MaxHeight = 800;

    sealed class Entry
    {
        public WriteableBitmap? Bitmap;
        public WriteableBitmap? Relief;
        public int Width;
        public int Height;
        public List<IStudioArtRequester> Waiting { get; } = [];
    }

    static readonly Dictionary<(int Art, int? Mask), Entry> Cache = [];

    public static StudioArtImage? FullImage(byte[] data, IStudioArtRequester requester, byte[]? mask = null)
    {
        var digest = (Services.StudioAssets.Digest(data), mask is null ? (int?)null : Services.StudioAssets.Digest(mask));
        if (Cache.TryGetValue(digest, out var entry))
        {
            if (entry.Bitmap is { } bitmap) return new StudioArtImage(bitmap, entry.Width, entry.Height, entry.Relief);
            if (!entry.Waiting.Contains(requester)) entry.Waiting.Add(requester);
            return null;
        }
        entry = new Entry();
        entry.Waiting.Add(requester);
        Cache[digest] = entry;
        StartDecode(data, mask, digest, entry);
        return null;
    }

    static async void StartDecode(byte[] data, byte[]? mask, (int Art, int? Mask) digest, Entry entry)
    {
        (int Width, int Height, byte[] Pixels, byte[]? Relief)? decoded = null;
        try
        {
            using var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(data.AsBuffer());
            stream.Seek(0);
            var decoder = await BitmapDecoder.CreateAsync(stream);
            var width = (int)decoder.OrientedPixelWidth;
            var height = (int)decoder.OrientedPixelHeight;
            var scale = Math.Min(1.0, MaxHeight / (double)height);
            var scaledWidth = Math.Max(1, (int)Math.Round(width * scale));
            var scaledHeight = Math.Max(1, (int)Math.Round(height * scale));
            var transform = new BitmapTransform
            {
                ScaledWidth = (uint)scaledWidth,
                ScaledHeight = (uint)scaledHeight,
                InterpolationMode = BitmapInterpolationMode.Fant,
            };
            var provider = await decoder.GetPixelDataAsync(
                BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, transform,
                ExifOrientationMode.RespectExifOrientation, ColorManagementMode.ColorManageToSRgb);
            var pixels = provider.DetachPixelData();
            if (!HasVisibleAlpha(pixels))
            {
                // The codec reported fully transparent pixels for opaque
                // artwork; force them opaque instead of rendering nothing.
                provider = await decoder.GetPixelDataAsync(
                    BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore, transform,
                    ExifOrientationMode.RespectExifOrientation, ColorManagementMode.ColorManageToSRgb);
                pixels = provider.DetachPixelData();
            }
            byte[]? relief = null;
            if (mask is not null)
            {
                try
                {
                    relief = await ApplyMask(mask, transform, pixels, width / (double)height);
                }
                catch (Exception error)
                {
                    AIROOMApp.Program.Log($"portrait mask FAIL 0x{error.HResult:X8} {error.GetType().Name}");
                }
            }
            decoded = (scaledWidth, scaledHeight, pixels, relief);
        }
        catch (Exception error)
        {
            AIROOMApp.Program.Log($"art FAIL 0x{error.HResult:X8} {error.GetType().Name} {error.Message}");
        }
        FinishDecode(digest, entry, decoded);
    }

    static async Task<byte[]?> ApplyMask(byte[] mask, BitmapTransform transform, byte[] pixels, double ratio)
    {
        using var stream = new InMemoryRandomAccessStream();
        await stream.WriteAsync(mask.AsBuffer());
        stream.Seek(0);
        var decoder = await BitmapDecoder.CreateAsync(stream);
        if (Math.Abs(decoder.PixelWidth / (double)decoder.PixelHeight - ratio) > 0.01) return null;
        var data = await decoder.GetPixelDataAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore,
            transform, ExifOrientationMode.IgnoreExifOrientation, ColorManagementMode.DoNotColorManage);
        var values = data.DetachPixelData();
        if (values.Length != pixels.Length) return null;
        var relief = new byte[pixels.Length];
        for (var i = 0; i < pixels.Length; i += 4)
        {
            var coverage = values[i];
            for (var channel = 0; channel < 4; channel++)
                pixels[i + channel] = (byte)((pixels[i + channel] * coverage + 127) / 255);
            relief[i + 3] = (byte)(pixels[i + 3] * 0.54);
        }
        return relief;
    }

    static WriteableBitmap MakeBitmap(int width, int height, byte[] pixels)
    {
        var bitmap = new WriteableBitmap(width, height);
        using var buffer = bitmap.PixelBuffer.AsStream();
        buffer.Write(pixels, 0, pixels.Length);
        bitmap.Invalidate();
        return bitmap;
    }

    static void FinishDecode((int Art, int? Mask) digest, Entry entry, (int Width, int Height, byte[] Pixels, byte[]? Relief)? decoded)
    {
        var queue = entry.Waiting.Count > 0
            ? ((FrameworkElement)entry.Waiting[0]).DispatcherQueue : null;
        if (queue is null)
        {
            Cache.Remove(digest);
            return;
        }
        queue.TryEnqueue(() =>
        {
            try
            {
                if (decoded is { } art)
                {
                    entry.Bitmap = MakeBitmap(art.Width, art.Height, art.Pixels);
                    if (art.Relief is { } relief) entry.Relief = MakeBitmap(art.Width, art.Height, relief);
                    entry.Width = art.Width;
                    entry.Height = art.Height;
                }
            }
            catch (Exception error)
            {
                AIROOMApp.Program.Log($"art FAIL 0x{error.HResult:X8} {error.GetType().Name} {error.Message}");
            }
            finally
            {
                var waiting = entry.Waiting.ToList();
                entry.Waiting.Clear();
                foreach (var requester in waiting)
                {
                    requester.InvalidateRender();
                }

            }
        });
    }

    /// <summary>Whether any of the sampled BGRA pixels is not fully transparent.</summary>
    internal static bool HasVisibleAlpha(byte[] pixels)
    {
        for (var i = 3; i < pixels.Length; i += 4 * 97)
        {
            if (pixels[i] > 0) return true;
        }
        return false;
    }
}
