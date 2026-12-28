using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics.Imaging;
using Windows.Storage;
using Windows.Storage.Streams;

namespace AIROOM.Desktop.Backend;

/// <summary>Read the same data package that triggered the paste or drop. The clipboard may
/// have changed by the time Windows delivers the items.</summary>
internal static class PastedFiles
{
    /// <summary>Words win over a picture of them, which word processors and spreadsheets put beside.</summary>
    public static DataPackageView? ClipboardFiles()
    {
        try
        {
            var content = Clipboard.GetContent();
            return IsFilePaste(content) ? content : null;
        }
        // Another program can hold the clipboard. Let the editor handle ordinary paste.
        catch (Exception error) when (error is UnauthorizedAccessException or System.Runtime.InteropServices.COMException) { return null; }
    }

    internal static bool IsFilePaste(DataPackageView content) =>
        content.Contains(StandardDataFormats.StorageItems) ||
        content.Contains(StandardDataFormats.Bitmap) && !content.Contains(StandardDataFormats.Text);

    public static async Task<AttachmentBatch> Read(DataPackageView content)
    {
        if (content.Contains(StandardDataFormats.StorageItems)) return Dropped(await content.GetStorageItemsAsync());

        var folder = Directory.CreateTempSubdirectory("airoom-paste-").FullName;
        try
        {
            var file = Path.Combine(folder, T.Of("貼上的圖片.png", "Pasted picture.png"));
            using var source = await (await content.GetBitmapAsync()).OpenReadAsync();
            using var pixels = await (await BitmapDecoder.CreateAsync(source)).GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied);
            using var made = new InMemoryRandomAccessStream();
            var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, made);
            encoder.SetSoftwareBitmap(pixels);
            await encoder.FlushAsync();
            made.Seek(0);
            await using var output = File.Create(file);
            await made.AsStreamForRead().CopyToAsync(output);
            return new([file], () => Release(folder));
        }
        catch { Release(folder); throw; }
    }

    public static AttachmentBatch Dropped(IReadOnlyList<IStorageItem> items) =>
        new(items.Select(item => item.IsOfType(StorageItemTypes.File) ? item.Path : null));

    static void Release(string folder)
    {
        try { Directory.Delete(folder, recursive: true); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Log.Write($"paste left 0x{error.HResult:X8}"); }
    }
}
