using AIROOM.Client;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text.Json;
using Windows.Storage.Streams;

namespace AIROOM.Desktop.Backend;

/// <summary>Small versions of the pictures in messages. Unlike <see cref="ArtStore"/> the whole picture is
/// let go once it was made small: a conversation can hold many, each up to 10 MB.</summary>
public sealed class Thumbnails(HostClient host)
{
    const int Pixels = 102;
    readonly Dictionary<Guid, Task<ImageSource?>> made = [];

    /// <summary>Null when the picture is gone or cannot be opened.</summary>
    public Task<ImageSource?> Of(Guid id)
    {
        if (made.TryGetValue(id, out var known) && !(known.IsCompletedSuccessfully && known.Result is null)) return known;
        return made[id] = Make(id);
    }

    async Task<ImageSource?> Make(Guid id)
    {
        try
        {
            var bytes = Convert.FromBase64String(await host.Call<string>("attachment.read", new { id }) ?? "");
            using var stream = new InMemoryRandomAccessStream();
            await stream.WriteAsync(bytes.AsBuffer());
            stream.Seek(0);
            var picture = new BitmapImage { DecodePixelHeight = Pixels };
            await picture.SetSourceAsync(stream);
            return picture;
        }
        catch (HostException) { return null; }
        catch (Exception error) when (error is FormatException or JsonException or System.Runtime.InteropServices.COMException)
        {
            Log.Write($"thumbnail 0x{error.HResult:X8}");
            return null;
        }
    }
}
