using AIROOM.Desktop.Shell;
using Microsoft.UI.Xaml;

namespace AIROOM.Desktop.Backend;

/// <summary>Asks where a new file goes and has it written there.</summary>
internal static class NewFile
{
    /// <summary>`write` gets the place with `/` between folders and says whether anything was written.</summary>
    public static async Task Save(UIElement from, string name, string kind, string extension, Func<string, Task<bool>> write)
    {
        var asked = DateTime.UtcNow;
        var suggestion = string.Concat(name.Select(letter => Path.GetInvalidFileNameChars().Contains(letter) ? '_' : letter)).Trim();
        if (await FilePickers.Save(from, suggestion.Length > 0 ? suggestion : "AI Room", kind, extension) is not { } path) return;
        if (!await write(path)) RemoveEmpty(path, asked);
    }

    /// <summary>The file Windows made when the place was chosen, if nothing came into it.</summary>
    static void RemoveEmpty(string path, DateTime asked)
    {
        try
        {
            var file = new FileInfo(path);
            if (file.Exists && file.Length == 0 && file.CreationTimeUtc >= asked) file.Delete();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Log.Write($"empty file {error.Message}"); }
    }
}
