using AIROOM.Desktop.Backend;
using Microsoft.UI.Xaml;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace AIROOM.Desktop.Shell;

/// <summary>Windows' own dialogs for choosing files and folders. They belong to the window the
/// element is in. Paths come back the way the host reads them, with `/`; null means cancelled.</summary>
internal static class FilePickers
{
    /// <summary>Without extensions any file can be chosen. An extension starts with a dot.</summary>
    public static Task<string?> File(UIElement from, params string[] extensions) => Choose(from, async window =>
    {
        var picker = Owned(new FileOpenPicker(), window);
        foreach (var extension in extensions.Length > 0 ? extensions : ["*"]) picker.FileTypeFilter.Add(extension);
        return (await picker.PickSingleFileAsync())?.Path;
    });

    /// <summary>Several files at once, of any kind; empty when cancelled.</summary>
    public static async Task<IReadOnlyList<string>> Files(UIElement from)
    {
        if (MainWindow.Of(from) is not { } window) return [];
        return await PickerSelection.Multiple(async () =>
        {
            var picker = Owned(new FileOpenPicker(), window);
            picker.FileTypeFilter.Add("*");
            var files = await picker.PickMultipleFilesAsync();
            return files is null ? [] : files.Select(file => SystemFiles.ToHost(file.Path));
        }, window.Warn);
    }

    public static Task<string?> Folder(UIElement from) => Choose(from, async window =>
    {
        var picker = Owned(new FolderPicker(), window);
        picker.FileTypeFilter.Add("*");
        return (await picker.PickSingleFolderAsync())?.Path;
    });

    /// <summary>Windows makes an empty file at once; the caller removes it when nothing is written.</summary>
    public static Task<string?> Save(UIElement from, string name, string kind, string extension) => Choose(from, async window =>
    {
        var picker = Owned(new FileSavePicker { SuggestedFileName = name, DefaultFileExtension = extension }, window);
        picker.FileTypeChoices.Add(kind, [extension]);
        return (await picker.PickSaveFileAsync())?.Path;
    });

    static async Task<string?> Choose(UIElement from, Func<MainWindow, Task<string?>> choose)
    {
        if (MainWindow.Of(from) is not { } window) return null;
        var path = await PickerSelection.Single(() => choose(window), window.Warn);
        return path is null ? null : SystemFiles.ToHost(path);
    }

    static TPicker Owned<TPicker>(TPicker picker, MainWindow window) where TPicker : class
    {
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(window));
        return picker;
    }
}
