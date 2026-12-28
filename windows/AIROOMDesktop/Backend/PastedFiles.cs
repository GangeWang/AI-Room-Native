using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics.Imaging;
using Windows.Storage.Streams;

namespace AIROOM.Desktop.Backend;

/// <summary>Files on the clipboard as paths. A picture without a file, such as a screenshot, is written to a
/// folder of its own first and deleted with this object: the host keeps the encrypted copy.</summary>
public sealed class PastedFiles : IDisposable
{
    string? folder;
    public IReadOnlyList<string> Paths { get; private init; } = [];

    /// <summary>Files, or a picture. Words win over a picture of them, which word processors and spreadsheets put beside.</summary>
    public static bool Any()
    {
        try
        {
            var content = Clipboard.GetContent();
            return content.Contains(StandardDataFormats.StorageItems) || content.Contains(StandardDataFormats.Bitmap) && !content.Contains(StandardDataFormats.Text);
        }
        // Another program can hold the clipboard.
        catch (Exception error) when (error is UnauthorizedAccessException or System.Runtime.InteropServices.COMException) { return false; }
    }

    public static async Task<PastedFiles> Read()
    {
        try
        {
            var content = Clipboard.GetContent();
            if (content.Contains(StandardDataFormats.StorageItems)) return new() { Paths = Dropped(await content.GetStorageItemsAsync()) };
            var folder = Directory.CreateTempSubdirectory("airoom-paste-").FullName;
            var file = Path.Combine(folder, T.Of("貼上的圖片.png", "Pasted picture.png"));
            var pasted = new PastedFiles { folder = folder, Paths = [file] };
            try
            {
                using var source = await (await content.GetBitmapAsync()).OpenReadAsync();
                using var pixels = await (await BitmapDecoder.CreateAsync(source)).GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied);
                using var made = new InMemoryRandomAccessStream();
                var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, made);
                encoder.SetSoftwareBitmap(pixels);
                await encoder.FlushAsync();
                made.Seek(0);
                await using var output = File.Create(file);
                await made.AsStreamForRead().CopyToAsync(output);
                return pasted;
            }
            catch { pasted.Dispose(); throw; }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
        {
            Log.Write($"paste 0x{error.HResult:X8}");
            return new();
        }
    }

    /// <summary>The paths of dropped or pasted files. Folders are left out: a message takes files.</summary>
    public static IReadOnlyList<string> Dropped(IReadOnlyList<Windows.Storage.IStorageItem> items) =>
        [.. items.Where(item => item.IsOfType(Windows.Storage.StorageItemTypes.File) && item.Path.Length > 0).Select(item => item.Path)];

    public void Dispose()
    {
        if (folder is null) return;
        try { Directory.Delete(folder, recursive: true); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Log.Write($"paste left 0x{error.HResult:X8}"); }
        folder = null;
    }
}
