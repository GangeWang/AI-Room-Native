using Microsoft.UI.Xaml;
using Microsoft.Windows.Storage.Pickers;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace AIROOM.Desktop.Pages.Members;

/// <summary>A picture the owner picks from the computer.</summary>
internal static class PictureFile
{
    /// <summary>Null when the owner changed their mind.</summary>
    public static async Task<string?> Pick(XamlRoot root)
    {
        var picker = new FileOpenPicker(root.ContentIslandEnvironment.AppWindowId)
        {
            SuggestedStartLocation = PickerLocationId.PicturesLibrary, ViewMode = PickerViewMode.Thumbnail,
        };
        foreach (var kind in new[] { ".png", ".jpg", ".jpeg", ".webp" }) picker.FileTypeFilter.Add(kind);
        return (await picker.PickSingleFileAsync())?.Path;
    }

    /// <summary>Whether Windows can really draw it: its name and its first bytes may lie.</summary>
    public static async Task<bool> Opens(string path)
    {
        try
        {
            using var file = File.OpenRead(path);
            using IRandomAccessStream stream = file.AsRandomAccessStream();
            var decoder = await BitmapDecoder.CreateAsync(stream);
            if (decoder.PixelWidth == 0 || decoder.PixelHeight == 0) return false;
            // Small, but read to the end, so half a file does not pass.
            var small = new BitmapTransform { ScaledWidth = Math.Min(64, decoder.PixelWidth), ScaledHeight = Math.Min(64, decoder.PixelHeight) };
            await decoder.GetPixelDataAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, small,
                ExifOrientationMode.IgnoreExifOrientation, ColorManagementMode.DoNotColorManage);
            return true;
        }
        catch (Exception error) { Log.Write($"picture does not open 0x{error.HResult:X8} {error.GetType().Name}"); return false; }
    }
}
