using Microsoft.UI.Xaml;
using Microsoft.Windows.Storage.Pickers;

namespace AIROOM.Desktop.Backend;

/// <summary>Windows' own pickers and File Explorer. Paths go to the host with `/` between folders.</summary>
internal static class SystemFiles
{
    /// <summary>Without extensions any file can be chosen. An extension starts with a dot.</summary>
    public static Task<IReadOnlyList<string>> PickFiles(XamlRoot root, Action<string> warn, params string[] extensions) =>
        PickerSelection.Multiple(async () => await PickFilesOrThrow(root, extensions), warn);

    /// <summary>The desk reports a failed read separately from a cancelled picker.</summary>
    public static async Task<IReadOnlyList<string>> PickFilesOrThrow(XamlRoot root, params string[] extensions)
    {
        var picker = new FileOpenPicker(root.ContentIslandEnvironment.AppWindowId) { SuggestedStartLocation = PickerLocationId.DocumentsLibrary };
        foreach (var extension in extensions.Length > 0 ? extensions : ["*"]) picker.FileTypeFilter.Add(extension);
        var picked = await picker.PickMultipleFilesAsync();
        return picked is null ? [] : [.. picked.Select(file => file.Path)];
    }

    public static Task<string?> PickFolder(XamlRoot root, Action<string> warn) =>
        PickerSelection.Single(async () =>
        {
            var picker = new FolderPicker(root.ContentIslandEnvironment.AppWindowId) { SuggestedStartLocation = PickerLocationId.DocumentsLibrary };
            return (await picker.PickSingleFolderAsync())?.Path;
        }, warn);

    public static string ToHost(string path) => path.Replace('\\', '/');

    public static bool Reveal(string path) => ExplorerSelection.Reveal(path);

    /// <summary>Shell path resolution can block, especially on a network share.</summary>
    public static Task<bool> RevealAsync(string path) => Task.Run(() => Reveal(path));

    public static string RevealProblem(string path) => T.Of(
        $"無法確認檔案總管是否已選取這個位置。請檢查路徑及權限。\n{path.Replace('/', '\\')}",
        $"Could not confirm the selection in File Explorer. Check the path and permissions.\n{path.Replace('/', '\\')}");
}
