using System.Security.Cryptography;
using AIROOM.Client;

namespace AIROOM.Desktop.Backend;

/// <summary>Pictures as bytes: those that ship with the app, and the owner's own, which the host
/// keeps encrypted. Read once, then remembered until the app ends.</summary>
public sealed class ArtStore(HostClient host)
{
    static readonly Dictionary<string, byte[]?> Bundled = [];
    readonly Dictionary<Guid, Task<byte[]?>> own = [];

    /// <summary>A short digest that names a picture in the decode caches.</summary>
    public static int Digest(byte[] data) => BitConverter.ToInt32(SHA256.HashData(data));

    public static byte[]? Image(string? file)
    {
        if (file is null) return null;
        if (Bundled.TryGetValue(file, out var known)) return known;
        var path = Path.Combine(AppContext.BaseDirectory, "Assets", Path.GetFileName(file));
        return Bundled[file] = File.Exists(path) ? File.ReadAllBytes(path) : null;
    }

    /// <summary>Null when the picture is gone or cannot be opened.</summary>
    public Task<byte[]?> Attachment(Guid id)
    {
        if (own.TryGetValue(id, out var known) && !(known.IsCompleted && known.Result is null)) return known;
        return own[id] = Read();

        async Task<byte[]?> Read()
        {
            try { return Convert.FromBase64String(await host.Call<string>("attachment.read", new { id }) ?? ""); }
            catch (Exception error) when (error is HostException or FormatException) { return null; }
        }
    }

    /// <summary>The picture a small round avatar is cut from, and where.</summary>
    public async Task<(byte[]? Data, Face Face)> Avatar(MemberLook look)
    {
        if (look.Avatar is { } avatar && await Attachment(avatar) is { } own) return (own, look.AvatarFace ?? new Face(0.5, 0.5, 1));
        return (await Portrait(look), look.Face ?? Face.Default);
    }

    public async Task<byte[]?> Portrait(MemberLook look) =>
        look.Portrait is { } portrait && await Attachment(portrait) is { } own ? own : Image(look.Art);
}
