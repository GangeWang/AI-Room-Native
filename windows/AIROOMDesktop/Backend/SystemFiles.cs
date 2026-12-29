using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.Windows.Storage.Pickers;

namespace AIROOM.Desktop.Backend;

/// <summary>Windows' own pickers and File Explorer. Paths go to the host with `/` between folders.</summary>
internal static class SystemFiles
{
    /// <summary>Without extensions any file can be chosen. An extension starts with a dot.</summary>
    public static async Task<IReadOnlyList<string>> PickFiles(XamlRoot root, params string[] extensions)
    {
        try { return await PickFilesOrThrow(root, extensions); }
        catch (COMException error) { Log.Write($"file picker 0x{error.HResult:X8}"); return []; }
    }

    /// <summary>The desk reports a failed read separately from a cancelled picker.</summary>
    public static async Task<IReadOnlyList<string>> PickFilesOrThrow(XamlRoot root, params string[] extensions)
    {
        var picker = new FileOpenPicker(root.ContentIslandEnvironment.AppWindowId) { SuggestedStartLocation = PickerLocationId.DocumentsLibrary };
        foreach (var extension in extensions.Length > 0 ? extensions : ["*"]) picker.FileTypeFilter.Add(extension);
        var picked = await picker.PickMultipleFilesAsync();
        return picked is null ? [] : [.. picked.Select(file => file.Path)];
    }

    public static async Task<string?> PickFolder(XamlRoot root)
    {
        try
        {
            var picker = new FolderPicker(root.ContentIslandEnvironment.AppWindowId) { SuggestedStartLocation = PickerLocationId.DocumentsLibrary };
            return (await picker.PickSingleFolderAsync())?.Path;
        }
        catch (COMException error) { Log.Write($"folder picker 0x{error.HResult:X8}"); return null; }
    }

    public static string ToHost(string path) => path.Replace('\\', '/');

    /// <summary>Opens File Explorer with this file or folder selected. False when it is not there.</summary>
    public static bool Reveal(string path)
    {
        path = path.Replace('/', '\\');
        // A name cannot contain a quote, so nothing can leave the quotes here.
        if (path.Contains('"') || !Path.Exists(path)) return false;
        try
        {
            using var explorer = Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{path}\"") { UseShellExecute = false });
            return explorer is not null;
        }
        catch (Win32Exception) { return false; }
    }
}
