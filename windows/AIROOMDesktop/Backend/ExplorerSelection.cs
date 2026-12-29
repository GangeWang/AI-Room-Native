using System.Runtime.InteropServices;

namespace AIROOM.Desktop.Backend;

/// <summary>Select the item in its parent folder. Explorer's command line can open the
/// desktop instead of the requested path, even when the process starts successfully.</summary>
internal static class ExplorerSelection
{
    public static bool Reveal(string path)
    {
        path = Path.TrimEndingDirectorySeparator(path.Replace('/', '\\'));
        if (path.Contains('"') || !Path.IsPathFullyQualified(path) || !Path.Exists(path)) return false;

        // A WinUI thread already uses STA. A background worker normally uses MTA.
        var apartment = Thread.CurrentThread.GetApartmentState() == ApartmentState.STA ? 2u : 0u;
        if (CoInitializeEx(0, apartment) < 0) return false;
        nint item = 0, name = 0;
        try
        {
            if (SHParseDisplayName(path, 0, out item, 0, 0) != 0 || item == 0) return false;
            const uint fileSystemPath = 0x80058000; // SIGDN_FILESYSPATH
            if (SHGetNameFromIDList(item, fileSystemPath, out name) != 0 || name == 0) return false;
            // With zero children, the absolute ID identifies the one item to select,
            // whether it is a folder or a file. Do not launch a second, unchecked fallback.
            return Select(path, Marshal.PtrToStringUni(name), () => SHOpenFolderAndSelectItems(item, 0, 0, 0));
        }
        finally
        {
            Marshal.FreeCoTaskMem(name);
            Marshal.FreeCoTaskMem(item);
            CoUninitialize();
        }
    }

    internal static bool Select(string path, string? resolved, Func<int> open) =>
        string.Equals(path, resolved, StringComparison.OrdinalIgnoreCase) && open() == 0; // S_OK

    [DllImport("ole32.dll")]
    static extern int CoInitializeEx(nint reserved, uint apartment);

    [DllImport("ole32.dll")]
    static extern void CoUninitialize();

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    static extern int SHParseDisplayName(string path, nint context, out nint item, uint attributes, nint result);

    [DllImport("shell32.dll")]
    static extern int SHGetNameFromIDList(nint item, uint format, out nint name);

    [DllImport("shell32.dll")]
    static extern int SHOpenFolderAndSelectItems(nint item, uint count, nint children, uint flags);
}
